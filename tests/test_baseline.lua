-- Baseline editing environment (F6) in a provisioned editor: LSP,
-- completion, snippets, Tree-sitter, Gitsigns, the explorer, Mason, and
-- their conservative-mode suspension.
local helpers = require("helpers")
local editor_fixture = require("editor_fixture")

local eq = MiniTest.expect.equality
local match = helpers.expect_match

local LUA_SOURCE = "local function target() end\ntarget()\n"

local ATTACHED = "return #vim.lsp.get_clients({ bufnr = ... }) > 0"
local HIGHLIGHTED = "return vim.treesitter.highlighter.active[...] ~= nil"
-- get_hunks() is nil only for buffers Gitsigns is not attached to.
local GIT_ATTACHED = "return require('gitsigns').get_hunks(...) ~= nil"
local DETACHED = "return #vim.lsp.get_clients({ bufnr = ... }) == 0"
local GIT_DETACHED = "return require('gitsigns').get_hunks(...) == nil"

local env, editor = nil, nil

local function current_buffer()
  return editor:lua("return vim.api.nvim_get_current_buf()")
end

local function edit(path)
  editor:lua("vim.cmd.edit(vim.fn.fnameescape(...))", { path })
  return current_buffer()
end

local function wait_for(code, bufnr)
  local chunk = code:gsub("%.%.%.", tostring(bufnr))
  return editor:wait(chunk)
end

local function holds(code, bufnr)
  return editor:lua(code, { bufnr })
end

---Start an editor with the fake server and return its log path.
local function start_with_fake_server(cwd, language)
  local log = helpers.temp_dir() .. "/requests.log"
  local personal = editor_fixture.fake_server_personal(log, language)
  local editor_env = vim.tbl_extend("force", env, { IARA_PERSONAL = personal })
  editor = editor_fixture.start(editor_env, cwd)
  return log
end

---Type `keys` in Insert mode, then request completion explicitly.
local function type_then_complete(keys)
  editor:input(keys)
  local typed = keys:sub(3)
  editor:wait(("return vim.fn.getline('.') == %q"):format(typed))
  editor:input("<C-Space>")
end

local function large_lua()
  local line = ("local value = %q\n"):format(("x"):rep(100))
  return line:rep(12000)
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      env = editor_fixture.provisioned()
    end,
    post_case = function()
      if editor then
        editor:stop()
        editor = nil
      end
    end,
  },
})

T["plain text leaves LSP unloaded until a supported filetype"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/notes.txt", "hello\n")
  helpers.write_file(dir .. "/main.lua", LUA_SOURCE)
  start_with_fake_server(dir)
  edit(dir .. "/notes.txt")
  eq(
    editor:lua([[
    vim.o.columns = 120
    require("iara.core.statusline").render()
    return vim.g.lspconfig ~= nil
  ]]),
    false
  )
  local buf = edit(dir .. "/main.lua")
  eq(wait_for(ATTACHED, buf), true)
end

T["Oil keeps the parent entry visible with hidden files off"] = function()
  local dir = helpers.temp_dir()
  local subdir = dir .. "/nested"
  vim.fn.mkdir(subdir, "p")
  helpers.write_file(subdir .. "/visible.txt", "")
  helpers.write_file(subdir .. "/.hidden", "")
  editor = editor_fixture.start(env, dir)
  edit(subdir .. "/visible.txt")
  editor:input(" d")
  eq(
    editor:wait([[
    return vim.bo.filetype == 'oil'
      and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
        :find('visible.txt', 1, true) ~= nil
  ]]),
    true
  )
  eq(
    editor:lua([[
    local oil = require('oil')
    local names = {}
    for line = 1, vim.api.nvim_buf_line_count(0) do
      local entry = oil.get_entry_on_line(0, line)
      names[line] = entry and entry.name
    end
    return names
  ]]),
    { "..", "visible.txt" }
  )
  editor:lua("vim.api.nvim_win_set_cursor(0, { 1, 0 })")
  editor:input("<CR>")
  local in_parent = "return require('oil').get_current_dir() == %q"
  eq(editor:wait(in_parent:format(dir .. "/")), true)
end

T["the Tree-sitter installer offers the requested languages"] = function()
  editor = editor_fixture.start(env, helpers.temp_dir())
  eq(editor:lua("return vim.fn.exists(':TSInstall')"), 2)
  eq(editor:lua("return vim.fn.exists(':TSUpdate')"), 2)
  eq(
    editor:lua([[
    local dir = require("iara.core.parsers").extra_runtime()
    return vim.tbl_contains(vim.api.nvim_list_runtime_paths(), dir)
      and vim.uv.fs_stat(dir .. "/parser") == nil
  ]]),
    true
  )
  local available =
    editor:lua("return vim.fn.getcompletion('TSInstall ', 'cmdline')")
  local requested = {
    "hcl",
    "terraform",
    "bash",
    "go",
    "c",
    "cpp",
    "java",
    "javascript",
    "typescript",
    "tsx",
    "rust",
  }
  for _, lang in ipairs(requested) do
    eq(vim.tbl_contains(available, lang), true)
  end
end

T["highlights C with the bundled Tree-sitter parser"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/main.c", "int main(void) { return 0; }\n")
  editor = editor_fixture.start(env, dir)
  local bufnr = edit(dir .. "/main.c")
  eq(wait_for(HIGHLIGHTED, bufnr), true)
  eq(holds("return vim.treesitter.get_parser(...):lang()", bufnr), "c")
end

T["goes to definition and completes from the server in Lua"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/main.lua", LUA_SOURCE)
  local log = start_with_fake_server(dir)
  local bufnr = edit(dir .. "/main.lua")
  eq(wait_for(ATTACHED, bufnr), true)
  editor:lua("vim.api.nvim_win_set_cursor(0, { 2, 0 })")
  editor:input("gd")
  eq(editor:wait("return vim.api.nvim_win_get_cursor(0)[2] == 15"), true)
  eq(editor:lua("return vim.api.nvim_win_get_cursor(0)"), { 1, 15 })
  type_then_complete("Goiara_f")
  eq(editor:wait("return require('cmp').visible()"), true)
  editor:input("<CR>")
  eq(editor:wait("return vim.fn.getline(3) == 'iara_fake_completion'"), true)
  editor:input("<Esc>")
  type_then_complete("oiara_sn")
  eq(editor:wait("return require('cmp').visible()"), true)
  editor:input("<CR>")
  eq(editor:wait("return vim.fn.getline(4) == 'iara_snippet(argument)'"), true)
  editor:input("<Esc>:write<CR>")
  eq(editor:wait("return not vim.bo.modified"), true)
  local saved = vim.fn.readfile(dir .. "/main.lua")
  eq(saved[3], "iara_fake_completion")
  local methods = vim.fn.readfile(log)
  eq(vim.tbl_contains(methods, "textDocument/semanticTokens/full"), false)
  eq(vim.tbl_contains(methods, "textDocument/documentColor"), false)
end

T["highlights eligible Lua with Tree-sitter"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/main.lua", LUA_SOURCE)
  editor = editor_fixture.start(env, dir)
  local bufnr = edit(dir .. "/main.lua")
  eq(wait_for(HIGHLIGHTED, bufnr), true)
end

T["Go projects show symbol documentation with K"] = function()
  if vim.fn.executable("go") ~= 1 then
    MiniTest.skip("Go is not installed")
  end
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/go.mod", "module example.com/api\n")
  local path = dir .. "/cmd/api/main.go"
  helpers.write_file(path, "package main\n")
  start_with_fake_server(vim.fs.dirname(path), "go")
  local bufnr = edit(path)
  eq(wait_for(ATTACHED, bufnr), true)
  eq(
    holds(
      [[
    local client = vim.lsp.get_clients({ bufnr = ..., name = "gopls" })[1]
    return client and client.config.root_dir
  ]],
      bufnr
    ),
    dir
  )
  editor:input("K")
  eq(
    editor:wait([[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(win).relative ~= "" then
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.fn.getbufline(buf, 1)[1] == "Iara hover documentation." then
          return true
        end
      end
    end
    return false
  ]]),
    true
  )
end

T["gx opens slow or unresolved links and falls back to hover"] = function()
  local dir = helpers.temp_dir()
  local path = dir .. "/main.lua"
  helpers.write_file(path, LUA_SOURCE)
  start_with_fake_server(dir)
  editor:lua([[
    vim.env.IARA_TEST_LINK_DELAY = "1200"
    vim.ui.open = function(url) _G.opened_doc = url end
  ]])
  eq(wait_for(ATTACHED, edit(path)), true)

  editor:input("gx")
  eq(editor:wait("return _G.opened_doc == 'https://example.com/docs'"), true)

  editor:lua("vim.api.nvim_win_set_cursor(0, {1, 17})")
  editor:input("gx")
  eq(
    editor:wait("return _G.opened_doc == 'https://example.com/docs/target'"),
    true
  )

  editor:lua("vim.api.nvim_win_set_cursor(0, {2, 0}); _G.opened_doc = nil")
  editor:input("gx")
  eq(editor:wait("return #vim.api.nvim_list_wins() == 2"), true)
  eq(editor:lua("return _G.opened_doc == nil"), true)
end

local SERVER_CASES = {
  { "main.sh", "bashls", "bash-language-server", "start" },
  { "main.c", "clangd", "clangd" },
  { "main.cpp", "clangd", "clangd" },
  { "main.rs", "rust_analyzer", "rust-analyzer" },
  { "main.js", "ts_ls", "typescript-language-server", "--stdio" },
  { "main.ts", "ts_ls", "typescript-language-server", "--stdio" },
  { "main.py", "pyright", "pyright-langserver", "--stdio" },
}

local function fake_servers(bin)
  local launch = "#!/bin/sh\nexec %s -l %s %s\n"
  local script = launch:format(
    vim.fn.shellescape(vim.v.progpath),
    vim.fn.shellescape(editor_fixture.FAKE_LSP),
    vim.fn.shellescape(bin .. "/requests.log")
  )
  for _, case in ipairs(SERVER_CASES) do
    local path = bin .. "/" .. case[3]
    helpers.write_file(path, script)
    assert(vim.uv.fs_chmod(path, 493))
  end
  helpers.write_file(
    bin .. "/cargo",
    [[#!/bin/sh
if [ "$1" = metadata ] && [ -n "${IARA_TEST_CARGO_METADATA:-}" ]; then
  printf '%s\n' "$IARA_TEST_CARGO_METADATA"
  exit 0
fi
exit 1
]]
  )
  assert(vim.uv.fs_chmod(bin .. "/cargo", 493))
end

T["starts language servers with their required arguments"] = function()
  local files = {}
  for _, case in ipairs(SERVER_CASES) do
    files[case[1]] = "\n"
  end
  local dir = editor_fixture.git_repo(files)
  local bin = helpers.temp_dir()
  fake_servers(bin)
  local editor_env = vim.tbl_extend("force", env, {
    PATH = bin .. ":" .. vim.env.PATH,
  })
  editor = editor_fixture.start(editor_env, dir)
  for _, case in ipairs(SERVER_CASES) do
    local file, server, executable, arg = unpack(case)
    local bufnr = edit(dir .. "/" .. file)
    eq(wait_for(ATTACHED, bufnr), true)
    local cmd = editor:lua(
      [[
      local buf, server = ...
      local client = vim.lsp.get_clients({ bufnr = buf, name = server })[1]
      return client and client.config.cmd
    ]],
      { bufnr, server }
    )
    eq(cmd, { bin .. "/" .. executable, arg })
  end
end

T["an async LSP root for an old buffer name is ignored"] = function()
  local repo = editor_fixture.git_repo({ ["a.lua"] = LUA_SOURCE })
  start_with_fake_server(repo)
  local bufnr = edit(repo .. "/a.lua")
  local roots = editor:lua(
    [[
    local buf = ...
    local resolve, accepted = {}, {}
    local gated = require("iara.core.lsp").gated_root_dir({
      root_dir = function(_, done) resolve[#resolve + 1] = done end,
    })
    local function accept(root) accepted[#accepted + 1] = root end
    gated(buf, accept)
    vim.api.nvim_buf_set_name(buf, vim.fs.dirname(
      vim.api.nvim_buf_get_name(buf)) .. "/b.lua")
    gated(buf, accept)
    resolve[2]("/new")
    resolve[1]("/old")
    return accepted
  ]],
    { bufnr }
  )
  eq(roots, { "/new" })
end

T["rust-analyzer attaches after asynchronous Cargo metadata"] = function()
  local dir = editor_fixture.git_repo({
    ["crate/Cargo.toml"] = '[package]\nname = "demo"\nversion = "0.1.0"\n',
    ["crate/src/main.rs"] = "fn main() {}\n",
  })
  local bin = helpers.temp_dir()
  fake_servers(bin)
  local editor_env = vim.tbl_extend("force", env, {
    PATH = bin .. ":" .. vim.env.PATH,
    IARA_TEST_CARGO_METADATA = vim.json.encode({ workspace_root = dir }),
  })
  editor = editor_fixture.start(editor_env, dir)
  local bufnr = edit(dir .. "/crate/src/main.rs")
  eq(wait_for(ATTACHED, bufnr), true)
  eq(
    holds(
      [[
      local clients = vim.lsp.get_clients({
        bufnr = ...,
        name = "rust_analyzer",
      })
      return clients[1] and clients[1].config.root_dir
    ]],
      bufnr
    ),
    dir
  )
end

T["Space ul stops and restarts Iara language servers"] = function()
  local dir = helpers.temp_dir()
  local path = dir .. "/main.lua"
  helpers.write_file(path, LUA_SOURCE)
  start_with_fake_server(dir)
  local bufnr = edit(path)
  eq(wait_for(ATTACHED, bufnr), true)
  editor:input(" ul")
  eq(wait_for(DETACHED, bufnr), true)
  eq(editor:lua("return vim.lsp.is_enabled('lua_ls')"), false)
  local other = dir .. "/other.lua"
  helpers.write_file(other, LUA_SOURCE)
  local other_buf = edit(other)
  eq(holds(DETACHED, other_buf), true)
  editor:input(" ul")
  eq(wait_for(ATTACHED, other_buf), true)
end

T["LSP preserves buffer mappings set before and after attach"] = function()
  local dir = helpers.temp_dir()
  local path = dir .. "/main.lua"
  helpers.write_file(path, LUA_SOURCE)
  start_with_fake_server(dir)
  editor:lua([[
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "lua",
      callback = function(event)
        vim.keymap.set("n", "gd", "<Nop>", { buffer = event.buf })
      end,
    })
  ]])
  local bufnr = edit(path)
  eq(wait_for(ATTACHED, bufnr), true)
  eq(editor:lua([[return vim.fn.maparg("gd", "n")]]), "<Nop>")
  editor:lua([[vim.keymap.set("n", "gx", "<Nop>", { buffer = 0 })]])
  editor:input(" ul")
  eq(wait_for(DETACHED, bufnr), true)
  eq(editor:lua([[return vim.fn.maparg("gd", "n")]]), "<Nop>")
  eq(editor:lua([[return vim.fn.maparg("gx", "n")]]), "<Nop>")
  eq(editor:lua([[return vim.fn.maparg("gD", "n")]]), "")
end

T["shows Git hunks for a changed tracked file"] = function()
  local repo = editor_fixture.git_repo({ ["main.lua"] = LUA_SOURCE })
  editor = editor_fixture.start(env, repo)
  local bufnr = edit(repo .. "/main.lua")
  eq(wait_for(GIT_ATTACHED, bufnr), true)
  editor:lua("vim.api.nvim_buf_set_lines(0, 1, 2, true, { 'changed()' })")
  local hunks = "return #(require('gitsigns').get_hunks(...) or {}) == 1"
  eq(wait_for(hunks, bufnr), true)
end

T["Git changes lists staged, unstaged, and untracked files"] = function()
  local repo = editor_fixture.git_repo({
    ["staged.txt"] = "before\n",
    ["worktree.txt"] = "before\n",
    ["clean.txt"] = "unchanged\n",
  })
  helpers.write_file(repo .. "/staged.txt", "staged change\n")
  eq(helpers.run({ "git", "add", "staged.txt" }, { cwd = repo }).code, 0)
  helpers.write_file(repo .. "/worktree.txt", "worktree change\n")
  helpers.write_file(repo .. "/untracked.txt", "untracked content\n")
  editor = editor_fixture.start(env, helpers.temp_dir())
  edit(repo .. "/worktree.txt")
  editor:input(" gS")
  eq(
    editor:wait([[
      local git = require("snacks").picker.get({ source = "git_status" })[1]
      if not git or #git:items() ~= 3 then return false end
      local status = {}
      for _, item in ipairs(git:items()) do status[item.file] = item.status end
      local source = vim.api.nvim_win_get_buf(git.main)
      return git:cwd() == vim.fs.dirname(vim.api.nvim_buf_get_name(source))
        and status["staged.txt"] == "M "
        and status["worktree.txt"] == " M"
        and status["untracked.txt"] == "??"
    ]]),
    true
  )
  editor:input("iworktree")
  eq(
    editor:wait([[
      local git = require("snacks").picker.get({ source = "git_status" })[1]
      local buf = git and git.preview.win.buf
      if not buf or not vim.api.nvim_buf_is_valid(buf) then return false end
      local preview = table.concat(vim.fn.getbufline(buf, 1, "$"), "\n")
      return preview:find("worktree change", 1, true) ~= nil
        and preview:find("before", 1, true) ~= nil
    ]]),
    true
  )
end

T["a large file attaches no server, parser, or Git work"] = function()
  local repo = editor_fixture.git_repo({
    ["large.lua"] = large_lua(),
    ["small.lua"] = LUA_SOURCE,
  })
  start_with_fake_server(repo)
  local large = edit(repo .. "/large.lua")
  local small = edit(repo .. "/small.lua")
  -- The small file proves activation ran; the large one must stay out.
  eq(wait_for(ATTACHED, small), true)
  eq(wait_for(GIT_ATTACHED, small), true)
  eq(holds(ATTACHED, large), false)
  eq(holds(HIGHLIGHTED, large), false)
  eq(holds(GIT_ATTACHED, large), false)
  editor:lua("vim.cmd.buffer(...)", { large })
  local statusline =
    editor:lua("return require('iara.core.statusline').render()")
  match(statusline, "conservative: large file")
end

T["a buffer that becomes conservative stops its services"] = function()
  local repo = editor_fixture.git_repo({ ["main.lua"] = LUA_SOURCE })
  start_with_fake_server(repo)
  local bufnr = edit(repo .. "/main.lua")
  eq(wait_for(ATTACHED, bufnr), true)
  eq(wait_for(GIT_ATTACHED, bufnr), true)
  eq(wait_for(HIGHLIGHTED, bufnr), true)
  editor:lua(
    "vim.api.nvim_buf_set_lines(0, -1, -1, true, { ('y'):rep(12000) })"
  )
  eq(wait_for(DETACHED, bufnr), true)
  eq(wait_for(GIT_DETACHED, bufnr), true)
  eq(holds(HIGHLIGHTED, bufnr), false)
end

T["resolves the server from Mason without changing PATH"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/main.lua", LUA_SOURCE)
  local data = env.XDG_DATA_HOME .. "/" .. env.NVIM_APPNAME
  local server = data .. "/mason/bin/lua-language-server"
  local script = "#!/bin/sh\nexec %q -l %q %q\n"
  local log = helpers.temp_dir() .. "/requests.log"
  helpers.write_file(
    server,
    script:format(vim.v.progpath, editor_fixture.FAKE_LSP, log)
  )
  vim.uv.fs_chmod(server, 493)
  editor = editor_fixture.start(env, dir)
  local bufnr = edit(dir .. "/main.lua")
  local attached = wait_for(ATTACHED, bufnr)
  local cmd = "local client = vim.lsp.get_clients({ bufnr = ... })[1]"
    .. " return client and client.config.cmd[1]"
  local used = holds(cmd, bufnr)
  local path = editor:lua("return vim.env.PATH")
  -- Later cases expect no Lua server in this shared installation.
  vim.fn.delete(data .. "/mason", "rf")
  eq(attached, true)
  eq(used, server)
  eq(path:find("mason", 1, true), nil)
end

T["a missing Lua server is reported and editing continues"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/main.lua", LUA_SOURCE)
  editor = editor_fixture.start(env, dir)
  edit(dir .. "/main.lua")
  local messages = editor:lua("return vim.fn.execute('messages')")
  match(messages, "lua_ls disabled: lua%-language%-server not found")
  editor:input("ox<Esc>")
  eq(editor:wait("return vim.fn.getline(2) == 'x'"), true)
end

T["the explorer hides dotfiles until toggled"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/visible.txt", "")
  helpers.write_file(dir .. "/.hidden_file", "")
  editor = editor_fixture.start(env, dir)
  editor:lua("vim.cmd('NvimTreeToggle')")
  local listed = "return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1,"
    .. " false), '\\n'):find(%q, 1, true) ~= nil"
  eq(editor:wait(listed:format("visible.txt")), true)
  eq(editor:lua(listed:format(".hidden_file")), false)
  editor:input("H")
  eq(editor:wait(listed:format(".hidden_file")), true)
end

return T
