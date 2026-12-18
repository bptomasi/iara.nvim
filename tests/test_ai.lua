-- Ask AI popup (AI1). The real `claude` and `codex` are never started:
-- the child's PATH holds only fake executables that record their argv
-- and stdin, then answer as the real CLIs' JSON output does.
local helpers = require("helpers")

local eq = MiniTest.expect.equality
local match = helpers.expect_match

local child = nil
local embedded = nil

-- Modes (FAKE_MODE): "stream" (default) sends one piece, waits for the
-- file `$FAKE_LOG.go`, then sends the rest; "hang" never answers;
-- "fail" exits 3 with a message on stderr; "auth" reports a missing
-- sign-in; "plain" prints plain text; "empty" exits 0 without an
-- answer, after a warning on stderr. Only absolute paths and shell
-- builtins are used, since PATH holds nothing else.
local FAKE = [[#!/bin/sh
log=$FAKE_LOG
if [ "$1 $2" = "debug models" ]; then
  printf '%s\n' '{"models":[{"slug":"mock-sol","display_name":"Mock Sol",'
  printf '%s\n' '"visibility":"list","supported_reasoning_levels":['
  printf '%s\n' '{"effort":"low"},{"effort":"high"}]},'
  printf '%s\n' '{"slug":"hidden-model","visibility":"hide"}]}'
  exit 0
fi
: > "$log.argv"
for arg in "$@"; do printf '[%s]\n' "$arg" >> "$log.argv"; done
/bin/cat > "$log.stdin"
pwd > "$log.cwd"
echo $$ > "$log.pid"
delta() {
  printf '{"type":"stream_event","event":{"type":"content_block_delta",'
  printf '"delta":{"type":"text_delta","text":"%s"}}}\n' "$1"
}
case "$FAKE_MODE" in
  read) /bin/cat reference.txt; exit $? ;;
  hang) exec /bin/sleep 30 ;;
  fail) echo "boom: model unavailable" >&2; exit 3 ;;
  auth)
    printf '{"type":"result","subtype":"success","is_error":true,'
    printf '"result":"Invalid API key. Please run /login"}\n'
    exit 1 ;;
  plain) echo "plain answer"; exit 0 ;;
  long)
    delta "good"
    delta "0123456789012345678901234567890123456789"
    delta "also dropped"
    exec /bin/sleep 30 ;;
  empty)
    echo "warning: quota low" >&2
    if [ "${0##*/}" = codex ]; then
      printf '{"type":"thread.started","thread_id":"t"}\n'
      printf '{"type":"turn.completed"}\n'
    else
      printf '{"type":"result","subtype":"success","is_error":false,'
      printf '"result":"  "}\n'
    fi
    exit 0 ;;
esac
if [ "${0##*/}" = codex ]; then
  printf '{"type":"thread.started","thread_id":"t"}\n'
  printf '{"type":"item.completed","item":{"id":"i","type":"reasoning",'
  printf '"text":"thinking"}}\n'
  printf '{"type":"item.completed","item":{"id":"j","type":"agent_message",'
  printf '"text":"Codex **answer**"}}\n'
  printf '{"type":"turn.completed"}\n'
  exit 0
fi
delta "Hello "
while [ ! -e "$log.go" ]; do /bin/sleep 0.02; done
delta "**world**\\n\\n- item"
printf '{"type":"result","subtype":"success","is_error":false,'
printf '"result":"Hello **world**"}\n'
]]

---Child-side helpers: collected notifications, a fake clipboard, and
---a project with a `.git` marker.
local CHILD_HELPERS = [[
local fake_bin, log, config = ...
vim.env.PATH = fake_bin
vim.env.FAKE_LOG = log
vim.env.XDG_STATE_HOME = vim.fs.dirname(log) .. "/state"
vim.g.mapleader = " "
_G.messages = {}
vim.notify = function(message) table.insert(_G.messages, message) end
_G.copied = {}
vim.g.clipboard = {
  name = "test",
  copy = { ["+"] = function(lines) _G.copied["+"] = lines end,
    ["*"] = function(lines) _G.copied["*"] = lines end },
  paste = { ["+"] = function() return _G.copied["+"] or {} end,
    ["*"] = function() return {} end },
}
ai = require("iara.extras.ai")
popup_mod = require("iara.extras.ai.popup")
conv_mod = require("iara.extras.ai.conversation")
ctx = require("iara.extras.agents.context")
ai.setup(config)

function _G.edit(dir, lines)
  vim.fn.mkdir(dir .. "/.git", "p")
  vim.cmd.edit(vim.fn.fnameescape(dir .. "/sample.lua"))
  vim.api.nvim_buf_set_lines(0, 0, -1, true, lines)
end

function _G.conversation_text()
  local popup = ai.current()
  return table.concat(vim.api.nvim_buf_get_lines(popup.buf, 0, -1, false),
    "\n")
end

function _G.wait_text(pattern)
  vim.wait(10000, function()
    return ai.current() ~= nil and conversation_text():find(pattern) ~= nil
  end, 20)
  return ai.current() and conversation_text()
end

function _G.wait_status(index, status)
  vim.wait(10000, function()
    local turn = ai.current().conversation.turns[index]
    return turn ~= nil and turn.status == status
  end, 20)
  return ai.current().conversation.turns[index].status
end

function _G.title()
  local chunks = vim.api.nvim_win_get_config(ai.current().input_win).title
  return table.concat(vim.tbl_map(function(c) return c[1] end, chunks))
end
]]

local LINES = {
  "local M = {}",
  "function M.add(a, b)",
  "  return a + b",
  "end",
  "return M",
}

local function fake_bin(names)
  local dir = helpers.temp_dir()
  for _, name in ipairs(names or { "claude", "codex" }) do
    helpers.write_file(dir .. "/" .. name, FAKE)
    vim.uv.fs_chmod(dir .. "/" .. name, tonumber("755", 8))
  end
  return dir
end

local function run(code, ...)
  return child.lua(code, { ... })
end

---Start the module in the child; returns the fake log prefix.
local function start(config, names)
  local bin = fake_bin(names)
  local log = helpers.temp_dir() .. "/fake"
  config = config or { extras = { ai = {} }, keymaps = {} }
  child.lua(CHILD_HELPERS, { bin, log, config })
  -- Never reach the real CLIs: both names must resolve to fakes or fail.
  for _, name in ipairs({ "claude", "codex" }) do
    local path = child.fn.exepath(name)
    assert(path == "" or vim.startswith(path, bin), "real CLI on PATH")
  end
  run("edit(...)", helpers.temp_dir(), LINES)
  return log
end

local function read(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()
  return content
end

local function wait_file(path)
  vim.wait(10000, function()
    return read(path) ~= nil and read(path) ~= ""
  end, 20)
  return read(path)
end

local function release(log)
  helpers.write_file(log .. ".go", "")
end

local function argv_of(log)
  local text = wait_file(log .. ".argv")
  local argv = {}
  for item in text:gmatch("%[(.-)%]\n") do
    table.insert(argv, item)
  end
  return argv
end

local CLAUDE_ARGS = {
  "-p",
  "--output-format",
  "stream-json",
  "--verbose",
  "--include-partial-messages",
  "--restricted",
  "--tools",
  "Read,Glob,Grep",
  "--permission-mode",
  "plan",
  "--strict-mcp-config",
  "--disable-slash-commands",
  "--no-session-persistence",
}

local CODEX_ARGS = {
  "exec",
  "--sandbox",
  "read-only",
  "-c",
  'approval_policy="never"',
  "-c",
  "mcp_servers={}",
  "--ephemeral",
  "--skip-git-repo-check",
  "--color",
  "never",
  "--json",
  "-",
}

---Select lines 2-3 linewise and ask `question` through the mapping.
local function ask_lines(question, key)
  child.type_keys("2GVj", key or " ai")
  child.type_keys(question, "<CR>")
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child = helpers.new_child()
    end,
    post_case = function()
      if embedded then
        embedded:stop()
        embedded = nil
      end
      child.stop()
    end,
  },
})

local function embedded_positions()
  return embedded:lua([[
    local top = vim.api.nvim_win_get_config(_G.popup.input_win)
    local body = vim.api.nvim_win_get_config(_G.popup.win)
    return { top.row, top.col, body.row, body.col }
  ]])
end

local function embedded_sidebar()
  return embedded:lua([[
    local win = _G.popup.sidebar.win
    local config = vim.api.nvim_win_get_config(win)
    return { config.row, config.col }
  ]])
end

local function send_mouse(action, row, col)
  embedded:request("nvim_input_mouse", { "left", action, "", 0, row, col })
  vim.wait(50)
end

local function open_embedded_session()
  embedded = require("ui_child").start(120, 35)
  embedded:lua([[
      vim.o.mouse = "a"
      _G.popup = require("iara.extras.ai.popup").open({
        conversation = { turns = {} },
        title = "Codex",
        location = ("project/subdirectory/"):rep(5) .. "sample.lua:2-3",
        excerpt = { "local example = 1" },
        filetype = "lua",
      })
    ]])
end

T["dragging the title moves the conversation, input and sidebar"] = function()
  open_embedded_session()
  local top, left, input = unpack(embedded_positions())
  local side_top, side_left = unpack(embedded_sidebar())
  send_mouse("press", top, left + 5)
  send_mouse("drag", top + 3, left + 12)
  send_mouse("release", top + 3, left + 12)
  eq(embedded_positions(), { top + 3, left + 7, input + 3, left + 7 })
  eq(embedded_sidebar(), { side_top + 3, side_left + 7 })
  eq(
    embedded:lua([[
      return vim.api.nvim_get_current_win() == _G.popup.input_win
        and vim.fn.mode() == "i"
    ]]),
    true
  )
  send_mouse("press", top + 3, left + 12)
  send_mouse("drag", 0, 0)
  send_mouse("release", 0, 0)
  eq(embedded_positions(), { 0, 0, input - top, 0 })
end

local function embedded_bounds()
  return embedded:lua("return _G.popup.bounds")
end

T["resizes all Ask AI panes by the bottom corner and by keys"] = function()
  open_embedded_session()
  match(embedded:wait_screen("Ask Codex"), "Ask Codex  sample%.lua:2%-3")
  local initial = embedded_bounds()
  eq({ initial.width, initial.height }, { 89, 18 })
  local _, side_left = unpack(embedded_sidebar())
  local row = initial.row + initial.height - 1
  local col = initial.col + initial.width - 1
  embedded:input("keep this draft")
  send_mouse("press", row, col)
  send_mouse("drag", row + 3, col + 4)
  send_mouse("release", row + 4, col + 5)
  local bigger = embedded_bounds()
  eq(bigger.height, initial.height + 4)
  eq(bigger.width, initial.width + 5)
  eq(embedded_sidebar(), { bigger.row, side_left + 5 })
  embedded:input("<M-h><M-j>")
  local smaller = embedded_bounds()
  eq(smaller.width, bigger.width - 4)
  eq(smaller.height, bigger.height + 2)
  eq(
    embedded:lua([[
    local api, popup = vim.api, _G.popup
    local side = api.nvim_win_get_config(popup.sidebar.win)
    local body = api.nvim_win_get_config(popup.win)
    local input = api.nvim_win_get_config(popup.input_win)
    return { api.nvim_get_mode().mode, vim.fn.getline(1),
      side.height + 2, body.row + body.height + 1 - input.row }
  ]]),
    { "i", "keep this draft", smaller.height, smaller.height }
  )
end

T["resizing preserves the sidebar text and the fitted size"] = function()
  open_embedded_session()
  local tick = "return vim.api.nvim_buf_get_changedtick(popup.sidebar.buf)"
  local before = embedded:lua(tick)
  embedded:input(("<M-l>"):rep(12))
  eq(embedded_bounds().width, 120)
  eq(embedded:lua(tick), before)
  embedded:resize(140, 35)
  eq(embedded_bounds().width, 120)
end

T["the Ask AI prompt and answer fit a short terminal"] = function()
  open_embedded_session()
  embedded:resize(120, 6)
  eq(
    embedded:lua([[
    local box = _G.popup.bounds
    return { box.row + box.height, vim.o.lines - vim.o.cmdheight,
      vim.api.nvim_win_get_height(_G.popup.input_win),
      vim.api.nvim_win_get_height(_G.popup.win) }
  ]]),
    { 5, 5, 1, 1 }
  )
end

T["resizes from the left edge with the editor focused"] = function()
  open_embedded_session()
  local initial = embedded_bounds()
  embedded:input("<Esc>")
  embedded:lua("vim.api.nvim_set_current_win(_G.popup.editor_win)")
  local row = initial.row + initial.height - 2
  send_mouse("press", row, initial.col)
  send_mouse("drag", row, initial.col - 5)
  send_mouse("release", row, initial.col - 5)
  local bigger = embedded_bounds()
  eq(bigger.col, initial.col - 5)
  eq(bigger.width, initial.width + 5)
  eq(
    embedded:lua("return vim.api.nvim_get_current_win() == popup.editor_win"),
    true
  )
end

T["clicking a question in the sidebar jumps to the conversation"] = function()
  open_embedded_session()
  local row, col = unpack(embedded:lua([[
    local popup = _G.popup
    popup.conversation.turns[1] = {
      backend = 'codex', status = 'done', question = 'A question',
      answer = 'An answer',
    }
    require('iara.extras.ai.popup').render(popup)
    local where = vim.api.nvim_win_get_config(popup.sidebar.win)
    for index, item in ipairs(popup.sidebar.rows) do
      if item.turn == 1 then
        return { where.row + index, where.col + 4 }
      end
    end
  ]]))
  send_mouse("press", row, col)
  send_mouse("release", row, col)
  eq(
    embedded:lua([[
    local popup = _G.popup
    return vim.api.nvim_get_current_win() == popup.win
      and vim.api.nvim_win_get_cursor(popup.win)[1] == popup.answer_rows[1]
  ]]),
    true
  )
end

T["streams a Claude answer from a read-only one-shot run"] = function()
  local log = start()
  ask_lines("What does it do?", " ac")
  eq(argv_of(log), CLAUDE_ARGS)
  local stdin = wait_file(log .. ".stdin")
  match(stdin, "Use tools only to read, list, or search files%. Do not edit")
  match(stdin, "Selection: linewise, lines 2%-3%.")
  match(stdin, "```lua\nfunction M%.add%(a, b%)\n  return a %+ b\n```")
  match(stdin, "Question:\nWhat does it do%?\n$")
  -- The first piece shows while the CLI still runs.
  match(run("return wait_text('Hello')"), "❯ What does it do%?\n\nHello $")
  eq(run("return ai.current().conversation.turns[1].status"), "running")
  match(run("return title()"), "answering")
  release(log)
  eq(run("return wait_status(1, 'done')"), "done")
  local text = run("return conversation_text()")
  match(text, "Hello %*%*world%*%*\n\n%- item$")
  eq(run("return title()"):find("answering"), nil)
  eq(
    run("return vim.treesitter.highlighter.active[ai.current().buf] ~= nil"),
    true
  )
end

T["prefers Codex when both CLIs are installed"] = function()
  local log = start()
  ask_lines("Explain")
  -- The fake records its arguments; its name shows it is the codex one.
  eq(argv_of(log), CODEX_ARGS)
  eq(run("return wait_status(1, 'done')"), "done")
  match(run("return conversation_text()"), "Codex %*%*answer%*%*$")
  match(run("return title()"), "Ask Codex")
end

T["the default falls back to Claude when Codex is unavailable"] = function()
  local log = start(nil, { "claude" })
  run("vim.env.FAKE_MODE = 'plain'")
  ask_lines("Explain")
  eq(argv_of(log), CLAUDE_ARGS)
  match(run("return title()"), "Ask Claude")
end

T["the Claude mapping reports a missing Claude even with Codex"] = function()
  local log = start(nil, { "codex" })
  ask_lines("Explain", " ac")
  match(run("return conversation_text()"), "Claude is not installed")
  eq(read(log .. ".argv"), nil)
end

T["uses the configured backend and command prefix"] = function()
  local config = {
    extras = {
      ai = { backend = "codex", argv = { "codex", "-m", "small" } },
    },
    keymaps = {},
  }
  local log = start(config)
  ask_lines("Explain")
  local expected = vim.list_extend({ "-m", "small" }, vim.deepcopy(CODEX_ARGS))
  eq(argv_of(log), expected)
  match(run("return title()"), "Ask Codex")
end

T["refuses a command with an unsafe argument"] = function()
  local cases = {
    { "claude", "--dangerously-skip-permissions" },
    { "claude", "--permission-mode=bypassPermissions" },
    { "codex", "-c", 'sandbox_mode="danger-full-access"' },
    { "codex", "--full-auto" },
  }
  for _, argv in ipairs(cases) do
    local refused = run(
      [[
      local backend = require("iara.extras.ai.backend")
      return backend.unsafe_argument(...)
    ]],
      argv
    )
    eq({ argv, type(refused) }, { argv, "string" })
  end
  local config = {
    extras = { ai = { backend = "claude", argv = { "claude", "--yolo" } } },
    keymaps = {},
  }
  local log = start(config)
  match(run("return table.concat(_G.messages, '\\n')"), "unsafe argument")
  ask_lines("Explain")
  eq(argv_of(log), CLAUDE_ARGS)
end

T["refuses every bypass argument of the agent terminals"] = function()
  start()
  local missing = run([[
    local unsafe = require("iara.extras.ai.backend").unsafe_argument
    local missing = {}
    for _, arg in ipairs(require("iara.extras.agents").BYPASS_ARGUMENTS) do
      if not unsafe({ "claude", arg }) then table.insert(missing, arg) end
    end
    return missing
  ]])
  eq(missing, {})
end

T["reports a command without a backend and ignores it"] = function()
  local config = { extras = { ai = { argv = { "claude" } } }, keymaps = {} }
  start(config)
  match(run("return table.concat(_G.messages, '\\n')"), "argv needs backend")
end

T["Ctrl-c closes the popup and releases the running request"] = function()
  local log = start()
  run("vim.env.FAKE_MODE = 'hang'")
  ask_lines("Explain")
  local pid = tonumber(wait_file(log .. ".pid"))
  eq(vim.uv.kill(pid, 0), 0)
  child.type_keys("<C-c>")
  vim.wait(5000, function()
    return vim.uv.kill(pid, 0) ~= 0
  end, 20)
  eq(vim.uv.kill(pid, 0) == 0, false)
  eq(run("return ai.current()"), vim.NIL)
  eq(run("return vim.fn.mode()"), "n")
  local floats = run([[
    return #vim.tbl_filter(function(win)
      return vim.api.nvim_win_get_config(win).relative ~= ""
    end, vim.api.nvim_list_wins())
  ]])
  eq(floats, 0)
  -- Four snapshots can be captured again: the popup released its own.
  local captured = run([[
    local count = 0
    for _ = 1, 4 do
      if ctx.capture({ mode = "reference" }) then count = count + 1 end
    end
    return count
  ]])
  eq(captured, 4)
end

T["shows a missing CLI in the popup and starts nothing"] = function()
  start(nil, {})
  ask_lines("Explain")
  local text = run("return wait_text('no AI CLI found')")
  match(text, "✗ no AI CLI found: install Codex")
  eq(run("return #ai.current().conversation.turns"), 0)
end

T["shows a missing configured CLI with its name"] = function()
  start({ extras = { ai = { backend = "codex" } }, keymaps = {} }, {
    "claude",
  })
  ask_lines("Explain")
  match(
    run("return wait_text('not installed')"),
    'Codex is not installed: "codex" was not found on PATH'
  )
end

T["shows a failing CLI's message and exit"] = function()
  start()
  run("vim.env.FAKE_MODE = 'fail'")
  ask_lines("Explain")
  eq(run("return wait_status(1, 'failed')"), "failed")
  match(
    run("return conversation_text()"),
    "✗ Codex failed: boom: model unavailable$"
  )
  match(run("return title()"), "failed")
end

---A run of `backend` that succeeds without answer text is a notice,
---with the CLI's exit status and stderr, not an empty "done" answer.
local function expect_no_answer(backend)
  start(nil, { backend:lower() })
  run("vim.env.FAKE_MODE = 'empty'")
  ask_lines("Explain")
  eq(run("return wait_status(1, 'failed')"), "failed")
  local notice = "✗ No answer received from %s %%(exit status 0%%): "
    .. "warning: quota low$"
  match(run("return conversation_text()"), notice:format(backend))
end

T["says when Claude finishes without an answer"] = function()
  expect_no_answer("Claude")
end

T["says when Codex finishes without an answer"] = function()
  expect_no_answer("Codex")
end

T["explains a missing sign-in"] = function()
  start()
  run("vim.env.FAKE_MODE = 'auth'")
  ask_lines("Explain", " ac")
  eq(run("return wait_status(1, 'failed')"), "failed")
  match(
    run("return conversation_text()"),
    "Claude is not signed in: run `claude` in a terminal and sign in"
  )
end

T["stops an answer at its deadline"] = function()
  start({ extras = { ai = { timeout_ms = 1000 } }, keymaps = {} })
  run("vim.env.FAKE_MODE = 'hang'")
  ask_lines("Explain")
  eq(run("return wait_status(1, 'failed')"), "failed")
  match(run("return conversation_text()"), "exceeded its 1000 ms deadline")
end

T["stops an answer over the answer cap"] = function()
  start()
  run("vim.env.FAKE_MODE = 'long'; conv_mod.LIMITS.answer_bytes = 16")
  ask_lines("Explain", " ac")
  eq(run("return wait_status(1, 'failed')"), "failed")
  match(run("return conversation_text()"), "the answer exceeded 0 KiB")
  eq(run("return ai.current().conversation.turns[1].answer"), "good")
  eq(run("return conversation_text():find('0123456789', 1, true)"), vim.NIL)
  eq(run("return require('iara.core.proc').active_count('iara-ai')"), 0)
end

T["refuses a selection over the context caps"] = function()
  start()
  run(
    "vim.api.nvim_buf_set_lines(0, 0, -1, true, vim.fn['repeat']({'x'}, 600))"
  )
  child.type_keys("ggVG", " ai")
  eq(run("return ai.current()"), vim.NIL)
  match(
    run("return table.concat(_G.messages, '\\n')"),
    "cannot ask about this selection: selection has 600 lines"
  )
  eq(run("return vim.fn.mode()"), "n")
end

T["captures charwise and blockwise selections exactly"] = function()
  local log = start()
  run("vim.env.FAKE_MODE = 'plain'")
  child.type_keys("2G0fMvt(", " ai", "Q1<CR>")
  local stdin = wait_file(log .. ".stdin")
  match(stdin, "Selection: charwise, line 2")
  match(stdin, "```lua\nM%.add\n```")
  eq(run("return wait_status(1, 'done')"), "done")
  match(run("return conversation_text()"), "plain answer")
  child.type_keys("<C-c>")
  vim.fn.delete(log .. ".stdin")
  child.type_keys("2G0<C-v>j$", " ai", "Q2<CR>")
  stdin = wait_file(log .. ".stdin")
  match(stdin, "Selection: blockwise, lines 2%-3")
  match(stdin, "```lua\nfunction M%.add%(a, b%)\n  return a %+ b\n```")
  match(run("return title()"), "sample%.lua:2%-3")
end

T["follow-up questions resend the excerpt and earlier turns"] = function()
  local log = start()
  ask_lines("First?", " ac")
  release(log)
  eq(run("return wait_status(1, 'done')"), "done")
  vim.fn.delete(log .. ".stdin")
  child.type_keys("Second?", "<CR>")
  local stdin = wait_file(log .. ".stdin")
  match(stdin, "```lua\nfunction M%.add")
  match(stdin, "Conversation so far:\n\nQuestion:\nFirst%?\n\nYour answer:\n")
  match(stdin, "Hello %*%*world%*%*\n\n%- item\n\nQuestion:\nSecond%?\n$")
  eq(run("return wait_status(2, 'done')"), "done")
  local text = run("return conversation_text()")
  match(text, "❯ First%?.*❯ Second%?")
end

T["refuses a question while one runs and past the turn limit"] = function()
  local log = start()
  run("conv_mod.LIMITS.turns = 1")
  ask_lines("First?", " ac")
  child.type_keys("Again", "<CR>")
  match(run("return wait_text('still running')"), "an answer is still running")
  local question = "local buf = ai.current().input_buf\n"
    .. "return vim.api.nvim_buf_get_lines(buf, 0, 1, true)[1]"
  eq(run(question), "Again")
  release(log)
  eq(run("return wait_status(1, 'done')"), "done")
  child.type_keys("<CR>")
  match(run("return wait_text('at most 1')"), "at most 1 questions per popup")
end

T["draws one straight frame split by the question"] = function()
  start()
  child.o.columns, child.o.lines = 120, 35
  ask_lines("Explain")
  eq(run("return wait_status(1, 'done')"), "done")
  local borders = run([[
    local popup = ai.current()
    local prompt = vim.api.nvim_win_get_config(popup.input_win)
    local body = vim.api.nvim_win_get_config(popup.win)
    local side = vim.api.nvim_win_get_config(popup.sidebar.win)
    return { prompt.border, body.border, side.col - prompt.col - prompt.width,
      body.row - prompt.row - prompt.height }
  ]])
  eq(borders[1][3], { "┬", "IaraSearchBorderFocus" })
  eq(borders[2][5], { "┴", "IaraSearchBorderFocus" })
  eq({ borders[3], borders[4] }, { 1, 2 })
  local lines = vim.split(tostring(child.get_screenshot()), "\n")
  local frame = {}
  for _, line in ipairs(lines) do
    for _, edge in ipairs({ "┌", "├", "└", "╭", "╰" }) do
      if line:find(edge, 1, true) then
        table.insert(frame, edge)
      end
    end
  end
  eq(frame, { "┌", "├", "└" })
  local screen = table.concat(lines, "\n")
  match(screen, "┌─ Ask Codex  sample%.lua:2%-3 ")
  match(screen, "⏎ ask · Esc normal · %^g actions · Alt%+h/j/k/l resize")
  match(screen, "┬─ Session")
  match(screen, "✓ 1%. Explain")
  match(screen, "│ ❯ ")
  eq(
    screen:find("Ask about this selection", 1, true)
      < screen:find("▎ Selection", 1, true),
    true
  )
end

T["the whole frame follows focus and hides context delimiters"] = function()
  start()
  child.o.columns, child.o.lines = 120, 35
  ask_lines("Explain")
  local function borders()
    return run([[
      local popup = ai.current()
      return vim.tbl_map(function(win)
        return vim.api.nvim_win_get_config(win).border[2][2]
      end, { popup.input_win, popup.win, popup.sidebar.win })
    ]])
  end
  local active = "IaraSearchBorderFocus"
  local idle = "IaraSearchBorder"
  eq(borders(), { active, active, active })
  local screen = tostring(child.get_screenshot())
  eq(screen:find("```lua", 1, true), nil)
  child.type_keys("<C-l>")
  eq(borders(), { active, active, active })
  run("ai.focus()")
  eq(borders(), { idle, idle, idle })
end

T["y copies the answer and o shows the whole excerpt"] = function()
  local log = start()
  run("vim.api.nvim_buf_set_lines(0, 0, -1, true, vim.fn['repeat']({'z'}, 12))")
  child.type_keys("ggVG", " ac", "Explain", "<CR>")
  release(log)
  eq(run("return wait_status(1, 'done')"), "done")
  child.type_keys("<Tab>", "y")
  eq(run("return _G.copied['+']"), { "Hello **world**", "", "- item" })
  local collapsed = run("return conversation_text()")
  eq(select(2, collapsed:gsub("\nz", "")), 6)
  child.type_keys("o")
  eq(select(2, run("return conversation_text()"):gsub("\nz", "")), 12)
  child.type_keys("i")
  eq(
    run("return vim.api.nvim_get_current_win() == ai.current().input_win"),
    true
  )
  eq(run("return vim.fn.mode()"), "i")
end

local function choose_action(name)
  run(
    [[
    local name = ...
    vim.ui.select = function(items, opts, select)
      assert(opts.prompt == "Ask AI actions")
      for _, item in ipairs(items) do
        if opts.format_item(item) == name then
          return select(item)
        end
      end
      error("missing action " .. name)
    end
  ]],
    name
  )
  child.type_keys("<C-g>")
end

local function question()
  return run([[
    return table.concat(vim.api.nvim_buf_get_lines(
      ai.current().input_buf, 0, -1, false), "\n")
  ]])
end

T["Escape keeps the question open in Normal mode"] = function()
  start()
  child.type_keys("2GVj", " ai", "keep the draft", "<Esc>", "<Esc>")
  eq(run("return vim.fn.mode()"), "n")
  eq(child.api.nvim_get_current_win(), run("return ai.current().input_win"))
  eq(question(), "keep the draft")
  child.type_keys("0v", "<Esc>")
  eq(run("return vim.fn.mode()"), "n")
  eq(question(), "keep the draft")
  child.type_keys("A", " and keep typing", "<Esc>")
  eq(question(), "keep the draft and keep typing")
  child.type_keys("q")
  eq(run("return ai.current()"), vim.NIL)
end

T["the actions menu cancels a request and keeps the popup open"] = function()
  local log = start()
  run("vim.env.FAKE_MODE = 'hang'")
  ask_lines("Explain")
  local pid = tonumber(wait_file(log .. ".pid"))
  child.type_keys("<Esc>")
  eq(run("return wait_status(1, 'running')"), "running")
  eq(vim.uv.kill(pid, 0), 0)
  choose_action("Cancel the answer")
  eq(run("return wait_status(1, 'cancelled')"), "cancelled")
  match(run("return title()"), "cancelled")
  match(run("return conversation_text()"), "Cancelled%.$")
  eq(vim.uv.kill(pid, 0) == 0, false)
  eq(run("return require('iara.core.proc').active_count('iara-ai')"), 0)
end

T["quit closes the whole workspace from any Ask AI pane"] = function()
  start()
  local editor = child.api.nvim_get_current_win()
  for index, keys in ipairs({ {}, { "<Tab>" }, { "<C-l>", "<Esc>" } }) do
    child.o.columns = 86
    child.type_keys("2GVj", " ai", "keep the draft", "<Esc>")
    run([[vim.o.columns = 120; vim.api.nvim_exec_autocmds("VimResized", {})]])
    if #keys > 0 then
      child.type_keys(unpack(keys))
    end
    local target = run(
      [[
      local popup = ai.current()
      return ({ popup.input_win, popup.win, popup.sidebar.win })[...]
    ]],
      index
    )
    eq(child.api.nvim_get_current_win(), target)
    child.type_keys(":q<CR>")
    eq(run("return ai.current()"), vim.NIL)
    eq(child.api.nvim_list_wins(), { editor })
  end
end

T["focus returns to the editor without closing the conversation"] = function()
  start()
  local editor = child.api.nvim_get_current_win()
  child.type_keys("2GVj", " ai", "keep the draft")
  choose_action("Back to editor")
  eq(child.api.nvim_get_current_win(), editor)
  child.type_keys("Go", "editing with Ask AI open", "<Esc>")
  eq(child.fn.getline("$"), "editing with Ask AI open")
  child.type_keys(" aq")
  eq(child.api.nvim_get_current_win(), run("return ai.current().input_win"))
  eq(question(), "keep the draft")
end

local function select_turn(index)
  child.type_keys("<C-l>")
  run(
    [[
    local side = ai.current().sidebar
    assert(vim.api.nvim_get_current_win() == side.win)
    for row, item in ipairs(side.rows) do
      if item.turn == ... then
        vim.api.nvim_win_set_cursor(side.win, { row, 0 })
        return
      end
    end
    error("question missing from the sidebar")
  ]],
    index
  )
end

T["session sidebar can jump to, copy and reuse an earlier turn"] = function()
  start()
  child.o.columns = 120
  run("vim.env.FAKE_MODE = 'plain'")
  ask_lines("First question")
  eq(run("return wait_status(1, 'done')"), "done")
  run("vim.env.FAKE_MODE = nil")
  child.type_keys("Second question", "<CR>")
  eq(run("return wait_status(2, 'done')"), "done")
  select_turn(1)
  child.type_keys("y", "<CR>")
  eq(run("return _G.copied['+']"), { "plain answer", "" })
  eq(
    run([[
    local popup = ai.current()
    return vim.api.nvim_get_current_win() == popup.win
      and vim.api.nvim_win_get_cursor(popup.win)[1] == popup.answer_rows[1]
  ]]),
    true
  )
  child.type_keys("]q")
  eq(
    run([=[return vim.api.nvim_win_get_cursor(0)[1]
    == ai.current().turn_rows[2]]=]),
    true
  )
  child.type_keys("[q")
  eq(
    run([=[return vim.api.nvim_win_get_cursor(0)[1]
    == ai.current().turn_rows[1]]=]),
    true
  )
  select_turn(1)
  child.type_keys("e")
  eq(question(), "First question")
end

T["session sidebar adapts without losing the draft"] = function()
  start()
  child.o.columns = 120
  child.type_keys("2GVj", " ai", "keep this draft")
  run([[vim.o.columns = 86; vim.api.nvim_exec_autocmds("VimResized", {})]])
  eq(run("return ai.current().sidebar.visible"), false)
  run([[
    vim.ui.select = function(items, opts, choose)
      assert(opts.prompt:find("Session", 1, true))
      for _, item in ipairs(items) do
        if opts.format_item(item) == "Pause auto-scroll" then
          return choose(item)
        end
      end
    end
  ]])
  child.type_keys("<C-l>")
  eq(run("return ai.current().autoscroll"), false)
  run([[vim.o.columns = 120; vim.api.nvim_exec_autocmds("VimResized", {})]])
  eq(run("return ai.current().sidebar.visible"), true)
  eq(question(), "keep this draft")
end

T["Normal Ask AI opens and resumes a question without an excerpt"] = function()
  local log = start()
  child.type_keys("2GVj<Esc>", " ai", "My draft")
  local popup_buf = run("return ai.current().buf")
  eq(run("return ai.current().excerpt"), {})
  eq(read(log .. ".stdin"), nil)

  child.type_keys("<Esc>", " aq", " ai")
  eq(run("return ai.current().buf"), popup_buf)
  eq(question(), "My draft")
  child.type_keys("<CR>")
  local stdin = wait_file(log .. ".stdin")
  match(stdin, "Question:\nMy draft\n$")
  eq(stdin:find("Selection:", 1, true), nil)
  eq(run("return wait_status(1, 'done')"), "done")
end

T["a general question reads files relative to the project root"] = function()
  local log = start()
  local root = run("return vim.fs.dirname(vim.api.nvim_buf_get_name(0))")
  helpers.write_file(root .. "/reference.txt", "Project reference\n")
  run(
    [[
    local root = ...
    vim.fn.mkdir(root .. "/src", "p")
    vim.cmd.edit(vim.fn.fnameescape(root .. "/src/main.lua"))
    vim.env.FAKE_MODE = "read"
  ]],
    root
  )
  child.type_keys(" ai", "Read reference.txt<CR>")
  eq(run("return wait_status(1, 'done')"), "done")
  eq(wait_file(log .. ".cwd"), root .. "\n")
  local stdin = wait_file(log .. ".stdin")
  eq(stdin:find("Workspace directory: " .. root, 1, true) ~= nil, true)
  match(stdin, "File open in the editor: src/main%.lua")
  match(run("return conversation_text()"), "Project reference")
end

T["outside Git Ask AI uses the current window directory"] = function()
  local log = start()
  local directory = helpers.temp_dir()
  run(
    [[
    vim.cmd.enew()
    vim.cmd.lcd(vim.fn.fnameescape(...))
  ]],
    directory
  )
  child.type_keys(" ai", "What is here?<CR>")
  eq(run("return wait_status(1, 'done')"), "done")
  eq(wait_file(log .. ".cwd"), directory .. "\n")
end

T["slash model sets Codex model and effort for the next turn"] = function()
  local log = start()
  child.type_keys(" ai", "First question<CR>")
  eq(run("return wait_status(1, 'done')"), "done")
  run([[
      vim.ui.select = function(items, opts, choose)
        if opts.kind == "iara_ask_model" then
          assert(#items == 3 and items[2].id == "mock-sol")
          choose(items[2])
        else
          assert(opts.kind == "iara_ask_effort" and #items == 3)
          assert(items[2].effort == "low" and items[3].effort == "high")
          choose(items[3])
        end
      end
    ]])
  child.type_keys("/model<CR>")
  eq(
    run([[
      return vim.wait(3000, function()
        return ai.current().conversation.model == "mock-sol"
      end, 20)
    ]]),
    true
  )
  eq(question(), "")
  eq(run("return #ai.current().conversation.turns"), 1)
  child.type_keys("Second question<CR>")
  eq(run("return wait_status(2, 'done')"), "done")
  local base = vim.list_slice(CODEX_ARGS, 1, #CODEX_ARGS - 1)
  eq(
    argv_of(log),
    vim.list_extend(
      base,
      { "--model", "mock-sol", "-c", 'model_reasoning_effort="high"', "-" }
    )
  )
  match(wait_file(log .. ".stdin"), "First question")
end

T["Claude model settings apply once both choices are confirmed"] = function()
  local log = start({ extras = { ai = { backend = "claude" } } })
  run([[
    vim.ui.select = function(items, opts, choose)
      if opts.kind == "iara_ask_model" then
        assert(items[3].id == "opus")
        choose(items[3])
      else
        choose(_G.confirm_model and items[4] or nil)
      end
    end
  ]])
  child.type_keys(" ai", "/model<CR>")
  eq(run("return ai.current().conversation.model"), vim.NIL)
  run("_G.confirm_model = true")
  child.type_keys("/model<CR>")
  eq(run("return ai.current().conversation.model"), "opus")
  release(log)
  child.type_keys("Ask Claude<CR>")
  eq(run("return wait_status(1, 'done')"), "done")
  eq(
    argv_of(log),
    vim.list_extend(
      vim.deepcopy(CLAUDE_ARGS),
      { "--model", "opus", "--effort", "high" }
    )
  )
end

local function attached_to_composer(win)
  return run(
    [[
    local api, win = vim.api, ...
    local input = ai.current().input_win
    local config = api.nvim_win_get_config(win)
    local start, menu = vim.fn.win_screenpos(input), vim.fn.win_screenpos(win)
    return { config.relative, config.win == input,
      menu[1] - start[1] - api.nvim_win_get_height(input),
      menu[2] - start[2], config.width == api.nvim_win_get_width(input) }
  ]],
    win
  )
end

T["a slash prefix suggests the model command below the composer"] = function()
  start()
  child.type_keys(" ai", "/mo")
  local win = run([[
    assert(vim.wait(3000, function() return ai.current().slash_win end, 20))
    return ai.current().slash_win
  ]])
  eq(attached_to_composer(win), { "win", true, 1, 0, true })
  eq(
    run("return vim.api.nvim_get_current_win() == ai.current().input_win"),
    true
  )
  child.type_keys("<M-l>", "<Tab>")
  eq(question(), "/model")
  eq(attached_to_composer(win), { "win", true, 1, 0, true })
  child.type_keys("<Esc>")
  eq(run("return vim.api.nvim_win_is_valid(...)", win), false)
  eq(question(), "/model")
end

T["model and thinking menus stay below the composer"] = function()
  start()
  run([[require("iara.core.select").setup()]])
  child.type_keys(" ai", "/model<CR>")
  eq(
    run([[
    return vim.wait(3000, function()
      return vim.fn.getline(2):find("Mock Sol", 1, true) ~= nil
    end, 20)
  ]]),
    true
  )
  eq(
    attached_to_composer(child.api.nvim_get_current_win()),
    { "win", true, 1, 0, true }
  )
  local menu = child.api.nvim_get_current_win()
  local config = child.api.nvim_win_get_config(menu)
  eq({ config.border[1][1], config.border[3][1] }, { "├", "┤" })
  child.o.columns = 140
  child.api.nvim_exec_autocmds("VimResized", {})
  eq(attached_to_composer(menu), { "win", true, 1, 0, true })
  child.type_keys("2")
  match(run("return vim.fn.getline(3)"), "high")
  eq(
    attached_to_composer(child.api.nvim_get_current_win()),
    { "win", true, 1, 0, true }
  )
  child.type_keys("3")
  eq(
    run([[
    local popup = ai.current()
    return { vim.api.nvim_get_current_win() == popup.input_win,
      vim.fn.mode(), popup.conversation.model, popup.conversation.effort }
  ]]),
    { true, "i", "mock-sol", "high" }
  )
end

T["the sidebar spaces out workspace, model and quick actions"] = function()
  start({ extras = { ai = { backend = "claude" } } })
  child.o.columns, child.o.lines = 120, 35
  child.type_keys(" ai")
  local function section_rows()
    return run([[
      local rows = ai.current().sidebar.rows
      return vim.tbl_map(function(row) return row.text end, rows)
    ]])
  end
  local rows = section_rows()
  eq(rows[1], "Workspace")
  eq(vim.list_slice(rows, 3, 8), {
    "",
    "Model",
    "CLI default",
    "Thinking · CLI default",
    "",
    "Quick actions",
  })
  run([[require("iara.core.select").setup()]])
  child.type_keys("/model<CR>", "3", "4")
  eq(vim.list_slice(section_rows(), 5, 6), { "Opus", "Thinking · high" })
end

T["history survives the popup and opens at the selected answer"] = function()
  start()
  ask_lines("Find this question")
  eq(run("return wait_status(1, 'done')"), "done")
  child.type_keys("Another question", "<CR>")
  eq(run("return wait_status(2, 'done')"), "done")
  child.type_keys("<C-c>")
  eq(
    run([[
    local history = require("iara.extras.ai.history")
    local entries = assert(history.list())
    local record = assert(history.read(entries[2].id))
    vim.ui.select = function(items, _, choose)
      assert(#items == 1 and items[1].id == entries[2].id)
      choose(items[1])
    end
    vim.cmd.IaraAskHistory("Find this question")
    local opened = vim.wait(2000, function()
      return vim.bo.filetype == "markdown"
    end)
    return { entries[1].title, entries[2].title, record.question,
      record.answer, opened, vim.bo.modifiable, vim.fn.getline(".") }
  ]]),
    {
      "Another question",
      "Find this question",
      "Find this question",
      "Codex **answer**",
      true,
      false,
      "Codex **answer**",
    }
  )
end

T["history combines answer text and project filters"] = function()
  start()
  local result = run([[
    local history = require("iara.extras.ai.history")
    local function save(question, answer, workspace)
      assert(history.save({
        question = question, answer = answer, backend = "codex",
        workspace = workspace,
      }, "sample.lua"))
    end
    save("one", "Needle", "/here")
    save("two", "Needle", "/elsewhere")
    save("three", "different", "/here")
    local opts
    package.loaded.snacks = {
      picker = { pick = function(config) opts = config end },
    }
    require("iara.extras.ai.history_picker").open("", nil, "/here")
    assert(vim.wait(1000, function() return opts end))
    vim.ui.input = function(_, done) done("needle") end
    local picker = { find = function() end }
    opts.actions.iara_project_answers(picker)
    assert(#opts.finder() == 2)
    opts.actions.iara_answer_text(picker)
    assert(vim.wait(1000, function() return #opts.finder() == 1 end))
    return opts.finder()[1].title
  ]])
  eq(result, "one")
end

local HISTORY_PREVIEW_PROBE = [[
    local history = require("iara.extras.ai.history")
    local function save(question)
      return assert(history.save({
        question = question, answer = question, backend = "codex",
      }, "sample.lua"))
    end
    local first, second = save("first"), save("second")
    local opts, reads = nil, {}
    package.loaded.snacks = {
      picker = { pick = function(config) opts = config end },
    }
    history.read_async = function(id, callback)
      assert(not reads[id], "repeated read")
      reads[id] = callback
    end
    require("iara.extras.ai.history_picker").open()
    assert(vim.wait(1000, function() return opts ~= nil end))
    local lines = {}
    local picker = { close = function(self) self.closed = true end }
    local preview = {
      reset = function() end, set_title = function() end,
      set_lines = function(_, value) lines = value end,
      highlight = function() end, win = { valid = function() return true end },
    }
    local function select_entry(id)
      local item = { id = id, title = "Title", time = 0, source = "sample.lua" }
      preview.item = item
      opts.preview({ preview = preview, picker = picker, item = item })
      assert(vim.wait(1000, function() return reads[id] ~= nil end))
      return item
    end
    select_entry(first)
    local item = select_entry(second)
    opts.confirm(picker, item)
    reads[first](assert(history.read(first)))
    assert(#lines == 0, "stale preview published")
    reads[second](assert(history.read(second)))
    assert(vim.wait(1000, function() return vim.bo.filetype == "markdown" end))
    return { lines[#lines], vim.fn.getline(".") }
]]

T["history shares reads and drops stale previews"] = function()
  start()
  eq(run(HISTORY_PREVIEW_PROBE), { "second", "second" })
end

T["opening a saved answer from the sidebar keeps the draft"] = function()
  start()
  child.o.columns, child.o.lines = 120, 35
  ask_lines("Find this question")
  eq(run("return wait_status(1, 'done')"), "done")
  child.type_keys("Unsent draft", "<C-l>")
  run([[
    local side = assert(ai.current().sidebar)
    assert(vim.api.nvim_get_current_win() == side.win)
    for i, row in ipairs(side.rows) do
      if row.text == "Search saved history" then
        vim.api.nvim_win_set_cursor(side.win, { i, 0 })
        break
      end
    end
    vim.ui.select = function(items, _, choose) choose(items[1]) end
  ]])
  child.type_keys("<CR>")
  eq(
    run([[
    assert(vim.wait(2000, function() return vim.bo.filetype == "markdown" end))
    local popup = assert(ai.current())
    local config = vim.api.nvim_win_get_config
    return { vim.fn.getline("."), config(popup.win).hide,
      config(popup.input_win).hide, config(popup.sidebar.win).hide }
  ]]),
    { "Codex **answer**", true, true, true }
  )
  child.type_keys(" aq")
  eq(question(), "Unsent draft")
  eq(
    run([[
    local api, popup = vim.api, ai.current()
    return { api.nvim_get_current_win() == popup.input_win,
      not api.nvim_win_get_config(popup.sidebar.win).hide }
  ]]),
    { true, true }
  )
end

T["a saved answer jumps to a source line moved by unsaved edits"] = function()
  start()
  local source = child.api.nvim_get_current_buf()
  ask_lines("Where is this defined?")
  eq(run("return wait_status(1, 'done')"), "done")
  child.type_keys("<C-c>")
  eq(
    run([[
    vim.ui.select = function(items, _, choose) choose(items[1]) end
    vim.cmd.IaraAskHistory()
    return vim.wait(2000, function() return vim.bo.filetype == 'markdown' end)
  ]]),
    true
  )
  local answer = child.api.nvim_get_current_win()
  child.api.nvim_buf_set_lines(source, 0, 0, false, { "-- inserted" })
  child.type_keys("go")
  eq(child.api.nvim_get_current_buf(), source)
  eq(child.api.nvim_win_get_cursor(0), { 3, 0 })
  eq(child.api.nvim_win_is_valid(answer), true)
  child.api.nvim_win_hide(0)
  child.type_keys("go")
  eq(child.api.nvim_get_current_buf(), source)
  eq(child.api.nvim_win_is_valid(answer), true)
end

T["a missing history source does not create a buffer"] = function()
  start()
  local file = helpers.temp_dir() .. "/missing.lua"
  eq(
    child.lua(
      [[
    local origin = require("iara.extras.ai.origin")
    local api = vim.api
    local buffers = api.nvim_list_bufs()
    local current = api.nvim_get_current_buf()
    local ok, message = origin.open({ kind = "text", path = ..., row = 0,
      col = 0 })
    return { ok == nil and message:find("unavailable", 1, true) ~= nil,
      vim.deep_equal(buffers, api.nvim_list_bufs()),
      current == api.nvim_get_current_buf() }
  ]],
      { file }
    ),
    { true, true, true }
  )
end

T["a history jump preserves unsaved edits with hidden disabled"] = function()
  start()
  local original = child.api.nvim_get_current_win()
  local buf = child.api.nvim_get_current_buf()
  local file = helpers.temp_dir() .. "/other.lua"
  helpers.write_file(file, "return 42\n")
  child.o.hidden = false
  child.lua(
    [[
    local origin = require("iara.extras.ai.origin")
    assert(origin.open({ kind = "text", path = ..., row = 0, col = 0 }))
  ]],
    { file }
  )
  eq(child.api.nvim_buf_get_name(0), file)
  eq(child.api.nvim_win_get_buf(original), buf)
end

T["favorites survive reload and deletion removes the record"] = function()
  start()
  eq(
    run([[
    local name = "iara.extras.ai.history"
    local history = require(name)
    local id = assert(history.save({
      question = "What is an iterator?", answer = "An object",
      backend = "claude",
    }, "sample.lua:2"))
    assert(history.set_saved(id, true))
    package.loaded[name] = nil
    history = require(name)
    local saved = assert(history.list())[1]
    assert(history.remove(id))
    return { saved.saved, saved.source, #assert(history.list()),
      history.read(id) == nil }
  ]]),
    { true, "sample.lua:2", 0, true }
  )
end

T["history can be disabled and failed answers are never saved"] = function()
  start()
  run("vim.env.FAKE_MODE = 'fail'")
  ask_lines("This request fails")
  eq(run("return wait_status(1, 'failed')"), "failed")
  eq(run("return #require('iara.extras.ai.history').list()"), 0)
  child.type_keys("<C-c>")
  run([[
    package.loaded['iara.extras.ai'] = nil
    ai = require('iara.extras.ai')
    ai.setup({ extras = { ai = { history = false } } })
    vim.env.FAKE_MODE = nil
  ]])
  ask_lines("Do not keep this question")
  eq(run("return wait_status(1, 'done')"), "done")
  eq(run("return #require('iara.extras.ai.history').list()"), 0)
end

T["code actions draft, switch providers, reuse and copy"] = function()
  local log = start()
  run("vim.env.FAKE_MODE = 'plain'")
  child.type_keys("2GVj", " ai")
  choose_action("Review for bugs")
  match(question(), "Review this selection for bugs")
  eq(read(log .. ".argv"), nil)
  child.type_keys("<CR>")
  eq(run("return wait_status(1, 'done')"), "done")
  choose_action("Switch to Claude")
  match(run("return title()"), "Ask Claude")
  choose_action("Edit last question")
  match(question(), "Review this selection for bugs")
  child.type_keys("<CR>")
  eq(run("return wait_status(2, 'done')"), "done")
  eq(argv_of(log), CLAUDE_ARGS)
  local transcript = run("return conversation_text()")
  match(transcript, "▎ Codex")
  match(transcript, "▎ Claude")
  choose_action("Copy conversation")
  local copied = run("return table.concat(_G.copied['+'], '\\n')")
  match(copied, "### Codex\n\nplain answer")
  match(copied, "### Claude\n\nplain answer")
end

T["PDF actions show prose and prepare a document question"] = function()
  local log = start()
  run([[ai.ask_pdf(vim.api.nvim_get_current_buf(), "sample.pdf",
    "A passage from the document.", 2, 3)]])
  local text = run("return conversation_text()")
  match(text, "Selected PDF text\nA passage from the document%.")
  eq(text:find("```", 1, true), nil)
  choose_action("Summarize the passage")
  eq(question(), "Summarize the main points of this passage.")
  choose_action("Explain the passage")
  eq(question(), "Summarize the main points of this passage.")
  eq(read(log .. ".argv"), nil)
  run("vim.api.nvim_buf_set_lines(ai.current().input_buf, 0, -1, false, {})")
  choose_action("Quiz me")
  match(question(), "Ask one question about this passage")
  eq(read(log .. ".argv"), nil)
end

T["text notes offer study templates"] = function()
  local log = start()
  child.bo.filetype = "markdown"
  child.type_keys("2GVj", " ai")
  choose_action("Make study cards")
  match(question(), "Create short question%-and%-answer cards")
  eq(read(log .. ".argv"), nil)
end

T["Ctrl-j adds a line to the question instead of sending it"] = function()
  local log = start()
  child.type_keys("2GVj", " ai", "one", "<C-j>", "two", "<CR>")
  match(wait_file(log .. ".stdin"), "Question:\none\ntwo\n$")
end

T[":IaraAsk asks about a range with a question"] = function()
  local log = start()
  run("vim.env.FAKE_MODE = 'plain'")
  child.cmd("3,4IaraAsk why this")
  local stdin = wait_file(log .. ".stdin")
  match(stdin, "Selection: linewise, lines 3%-4%.")
  match(stdin, "Question:\nwhy this\n$")
  match(run("return title()"), "sample%.lua:3%-4")
  eq(argv_of(log), CODEX_ARGS)
end

T["is not set up when disabled and keeps user mappings"] = function()
  start({ extras = { ai = false }, keymaps = {} })
  eq(child.fn.exists(":IaraAsk"), 0)
  eq(child.fn.maparg(" ai", "x"), "")
  eq(child.fn.maparg(" ai", "n"), "")
  eq(child.fn.maparg(" ac", "x"), "")
  child.stop()
  child = helpers.new_child()
  start({
    extras = { ai = {} },
    keymaps = {
      ["n <leader>ai"] = false,
      ["x <leader>ai"] = false,
      ["x <leader>ac"] = false,
    },
  })
  eq(child.fn.exists(":IaraAsk"), 2)
  eq(child.fn.maparg(" ai", "x"), "")
  eq(child.fn.maparg(" ai", "n"), "")
  eq(child.fn.maparg(" ac", "x"), "")
end

-- Decoders (pure) -----------------------------------------------------------

local backend = require("iara.extras.ai.backend")

local function feed(name, lines)
  local decode = backend.decoder(name)
  local text, errors = {}, {}
  for _, line in ipairs(lines) do
    local event = decode(line)
    table.insert(text, event.text)
    table.insert(errors, event.error)
  end
  return table.concat(text), errors
end

T["Claude decoder uses whole messages when no pieces stream"] = function()
  local text = feed("claude", {
    '{"type":"assistant","message":{"content":[{"type":"text","text":"A"},'
      .. '{"type":"tool_use"},{"type":"text","text":"B"}]}}',
    '{"type":"result","subtype":"success","is_error":false,"result":"AB"}',
  })
  eq(text, "AB")
  text = feed("claude", {
    '{"type":"result","subtype":"success","is_error":false,"result":"R"}',
  })
  eq(text, "R")
  local _, errors = feed("claude", {
    '{"type":"result","subtype":"error_max_turns","is_error":true}',
  })
  eq(errors, { "error_max_turns" })
end

T["decoders treat other lines as text and report Codex failures"] = function()
  eq(feed("claude", { "not json" }), "not json\n")
  local text, errors = feed("codex", {
    '{"type":"item.completed","item":{"type":"agent_message","text":"A"}}',
    '{"type":"item.completed","item":{"type":"agent_message","text":"B"}}',
    '{"type":"turn.failed","error":{"message":"usage limit"}}',
  })
  eq(text, "A\n\nB")
  eq(errors, { "usage limit" })
end

return T
