--- Route Vim editing keys to the active zsh prompt, while keeping terminal
--- scrollback and editor shortcuts in Neovim's Normal mode.
local M = {}
local api = vim.api
local shells = {}
local listening, listener_id
local module_path =
  vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
local startup = vim.fs.dirname(module_path) .. "/zsh"
local enter_vi = "\27[>1337~"

local function supports(record)
  if record.role == "agent" or vim.fs.basename(record.argv[1]) ~= "zsh" then
    return false
  end
  -- Leave script and custom command invocations to their own startup.
  for index = 2, #record.argv do
    if not record.argv[index]:match("^%-[il]+$") then
      return false
    end
  end
  return true
end

function M.environment(record)
  local env = record.env
  if not supports(record) then
    return next(env) and env or nil
  end
  local launch_env = vim.tbl_extend("force", env, { ZDOTDIR = startup })
  launch_env.IARA_ORIGINAL_ZDOTDIR = env.ZDOTDIR or vim.env.ZDOTDIR
  return launch_env
end

local function key_set(keys)
  local result = {}
  for _, key in ipairs(keys) do
    result[vim.keycode(key)] = true
  end
  return result
end

local SCROLLBACK = key_set({
  "j",
  "k",
  "g",
  "G",
  "/",
  "?",
  "v",
  "V",
  "<C-v>",
  "[",
  "]",
  "<PageUp>",
  "<PageDown>",
  "<C-b>",
  "<C-f>",
  "<C-u>",
})
local NAVIGATION = key_set({
  ":",
  "<Tab>",
  "<S-Tab>",
  "<C-^>",
  "<C-6>",
  "<C-h>",
  "<C-j>",
  "<C-k>",
  "<C-l>",
  "<C-d>",
  "<F7>",
})
local WHEEL = key_set({ "<ScrollWheelUp>", "<ScrollWheelDown>" })
local CTRL_W = vim.keycode("<C-w>")
local LEFT_MOUSE = vim.keycode("<LeftMouse>")

local SPECIAL = {
  [vim.keycode("<CR>")] = "\r",
  [vim.keycode("<BS>")] = "\127",
  [vim.keycode("<Del>")] = "\27[3~",
  [vim.keycode("<Left>")] = "\27[D",
  [vim.keycode("<Right>")] = "\27[C",
  [vim.keycode("<Up>")] = "\27[A",
  [vim.keycode("<Down>")] = "\27[B",
}

local function stop_listening(shell)
  if listening == shell then
    listening = nil
    vim.on_key(nil, listener_id)
  end
end

local function end_edit(shell)
  shell.editing, shell.caret = false, nil
  stop_listening(shell)
end

local function send(shell, bytes)
  local ok = pcall(api.nvim_chan_send, shell.job, bytes)
  if not ok then
    end_edit(shell)
  end
  return ok
end

local function leaves_prompt(shell, typed)
  if SCROLLBACK[typed] then
    return true
  end
  if WHEEL[typed] or typed == LEFT_MOUSE then
    local mouse = vim.fn.getmousepos()
    return mouse.winid == api.nvim_get_current_win()
      and (WHEEL[typed] or mouse.line < (shell.row or 0))
  end
  return false
end

local function editor_key(shell, typed)
  if typed == CTRL_W or shell.window_command then
    shell.window_command = typed == CTRL_W or typed:match("^[%dg]$") ~= nil
    return true
  end
  if leaves_prompt(shell, typed) then
    end_edit(shell)
    return true
  end
  return NAVIGATION[typed]
end

local function input_bytes(typed)
  if SPECIAL[typed] then
    return SPECIAL[typed]
  end
  if #typed == 1 or (typed:byte(1) >= 0xC2 and vim.fn.strchars(typed) == 1) then
    return typed
  end
end

local function shell_key(key, typed)
  local shell = listening
  if
    not shell
    or key ~= typed
    or typed == ""
    or typed == shell.leader
    or api.nvim_get_current_buf() ~= shell.buf
    or api.nvim_get_mode().mode ~= "nt"
  then
    return
  end
  -- Which-key reads its menu keys directly, without changing Normal mode.
  local which_key = package.loaded["which-key.state"]
  if which_key and which_key.state then
    return
  end
  if editor_key(shell, typed) then
    return
  end
  local bytes = input_bytes(typed)
  if bytes and send(shell, bytes) then
    return ""
  end
end

local function start_listening(shell)
  if not shell.editing or listening == shell then
    return
  end
  listener_id = listener_id or api.nvim_create_namespace("iara.terminal.vi")
  listening = shell
  vim.on_key(shell_key, listener_id)
end

function M.leave_input(bufnr)
  local shell = shells[bufnr]
  if shell and (shell.mode == "input" or shell.mode == "normal") then
    shell.editing, shell.window_command, shell.caret = true, false, nil
    shell.leader = vim.keycode(vim.g.mapleader or "\\")
    if shell.mode == "input" then
      shell.mode = "normal"
      send(shell, enter_vi)
    end
    start_listening(shell)
  end
end

local function sync_cursor(shell)
  if
    not shell.caret
    or listening ~= shell
    or api.nvim_get_mode().mode ~= "nt"
  then
    return
  end
  local row, column = unpack(shell.caret)
  local line = api.nvim_buf_get_lines(shell.buf, row - 1, row, false)[1]
  -- TermRequest can run before Neovim copies the PTY grid into the buffer.
  if not line or vim.fn.strdisplaywidth(line) <= column then
    return
  end
  local win = api.nvim_get_current_win()
  local byte = vim.fn.virtcol2col(win, row, column + 1)
  if byte > 0 then
    shell.caret = nil
    api.nvim_win_set_cursor(win, { row, byte - 1 })
  end
end

local function handle_request(data, shell)
  local mode = data.sequence:match("^\27%]1337;IaraZle=(%a+)$")
  if mode == "cursor" then
    local cursor = data.cursor
    if cursor[1] > 0 then
      shell.row, shell.caret = cursor[1], shell.editing and cursor or nil
      sync_cursor(shell)
    end
    return
  end
  if mode ~= "input" and mode ~= "normal" and mode ~= "done" then
    return
  end
  shell.mode = mode
  if shell.editing and mode ~= "normal" then
    local focused = listening == shell
    end_edit(shell)
    if focused and api.nvim_get_mode().mode == "nt" then
      vim.cmd.startinsert()
    end
  end
end

local function watch_cursor(shell)
  api.nvim_buf_attach(shell.buf, false, {
    on_lines = function()
      if shell.closed then
        return true
      end
      if shell.caret and listening == shell and not shell.cursor_scheduled then
        shell.cursor_scheduled = true
        vim.schedule(function()
          shell.cursor_scheduled = false
          sync_cursor(shell)
        end)
      end
    end,
  })
end

local function watch_focus(shell)
  api.nvim_create_autocmd({ "BufEnter", "BufLeave" }, {
    buffer = shell.buf,
    callback = function(args)
      if args.event == "BufLeave" then
        stop_listening(shell)
      else
        start_listening(shell)
        sync_cursor(shell)
      end
      return shell.closed
    end,
  })
end

local function watch(shell)
  api.nvim_create_autocmd("TermRequest", {
    buffer = shell.buf,
    callback = function(args)
      handle_request(args.data, shell)
    end,
  })
  api.nvim_create_autocmd("TermEnter", {
    buffer = shell.buf,
    callback = function()
      end_edit(shell)
      if shell.mode == "normal" then
        send(shell, "i")
      end
    end,
  })
  api.nvim_create_autocmd({ "TermClose", "BufWipeout" }, {
    buffer = shell.buf,
    once = true,
    callback = function()
      shells[shell.buf] = nil
      shell.closed = true
      end_edit(shell)
    end,
  })
end

function M.attach(record)
  local bufnr = record.bufnr
  if supports(record) and not shells[bufnr] then
    local shell = { job = record.job, buf = bufnr }
    shells[bufnr] = shell
    watch(shell)
    watch_focus(shell)
    watch_cursor(shell)
  end
end

return M
