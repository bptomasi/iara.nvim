-- Real Git repositories and the provisioned Iara pickers.
local helpers = require("helpers")
local fixture = require("lazy_fixture")
local editor_fixture = require("editor_fixture")
local eq = MiniTest.expect.equality

local env, editor, repo

local function git(...)
  return fixture.git({ ... }, repo)
end

local function write(path, text)
  helpers.write_file(repo .. "/" .. path, text .. "\n")
end

local function setup()
  repo = editor_fixture.git_repo({
    ["old.go"] = "first\nkeep\n",
    ["clean.txt"] = "clean\n",
  })
  git("tag", "base-fixture")
  git("branch", "review-base")
  git("mv", "old.go", "service.go")
  git("commit", "-qm", "Rename service")
  write("service.go", "latest\nkeep\nNewServeMux()")
  git("add", "--", "service.go")
  git("commit", "-qm", "Add HTTP route")
  editor = editor_fixture.start(env, repo)
  editor:lua(
    "vim.o.columns = 140; vim.o.lines = 40; vim.cmd.edit(...)",
    { repo .. "/service.go" }
  )
end

local T = MiniTest.new_set({
  hooks = {
    pre_once = function()
      env = editor_fixture.provisioned()
    end,
    pre_case = setup,
    post_case = function()
      if editor then
        editor:stop()
      end
    end,
  },
})

local PICKER = [[
  local picker = require("snacks").picker.get({ source = %q })[1]
]]

local function picker_lua(source, code)
  return editor:lua(PICKER:format(source) .. code)
end

local function await_count(source, n)
  local code = PICKER:format(source)
    .. ("return picker ~= nil and #picker:items() == %d"):format(n)
  eq(editor:wait(code, 5000), true)
end

local function choose(source, text)
  local code = ([[
    for i, item in ipairs(picker:items()) do
      if item.text:find(%q, 1, true) then
        picker.list:move(i, true)
        return true
      end
    end
    return false
  ]]):format(text)
  eq(picker_lua(source, code), true)
end

local function wait_for_tab()
  eq(editor:wait("return #vim.api.nvim_list_tabpages() == 2", 5000), true)
end

local function await_preview(source, text)
  local code = PICKER:format(source)
    .. ([=[
    if not picker or not picker.preview.win:valid() then return false end
    local buf = picker.preview.win.buf
    for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      if line:find(%q, 1, true) then return true end
    end
    return false
  ]=]):format(text)
  eq(editor:wait(code, 5000), true)
end

local function patch_text()
  wait_for_tab()
  eq(editor:lua("return vim.bo.filetype"), "diff")
  eq(editor:lua("return vim.bo.readonly and not vim.bo.modifiable"), true)
  return editor:lua([[
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
  ]])
end

T["stages and unstages the selected hunk in the real index"] = function()
  write("service.go", "proposed\nkeep\nNewServeMux()")
  editor:input(" gS")
  await_count("git_status", 1)
  editor:input("D")
  await_count("git_diff", 1)
  editor:input("S")
  local staged = PICKER:format("git_diff")
    .. "return picker and picker:current() and picker:current().staged"
  eq(editor:wait(staged, 3000), true)
  eq(git("show", ":service.go"):match("^proposed"), "proposed")
  editor:input("S")
  local unstaged = PICKER:format("git_diff")
    .. "return picker and picker:current() and not picker:current().staged"
  eq(editor:wait(unstaged, 3000), true)
  eq(git("show", ":service.go"):match("^latest"), "latest")
end

T["shows staged and unstaged diffs and filters files"] = function()
  write("service.go", "staged\nkeep\nNewServeMux()")
  git("add", "--", "service.go")
  write("service.go", "staged\nunstaged\nNewServeMux()")
  write("new.txt", "new")
  editor:input(" gS")
  await_count("git_status", 2)
  editor:input("<A-n>")
  await_count("git_status", 1)
  eq(picker_lua("git_status", "return picker:current().file"), "new.txt")
  editor:input("<A-u>")
  await_count("git_status", 1)
  eq(picker_lua("git_status", "return picker:current().status"), "MM")
  editor:input("q")
  editor:input(" gd")
  await_count("git_diff", 2)
  local changes = picker_lua(
    "git_diff",
    [[
    local found = {}
    for _, item in ipairs(picker:items()) do
      found[item.staged and "staged" or "unstaged"] = item.diff
    end
    return found
  ]]
  )
  eq(changes.staged:find("+staged", 1, true) ~= nil, true)
  eq(changes.unstaged:find("+unstaged", 1, true) ~= nil, true)
  choose("git_diff", "service.go:2")
  editor:input("<CR>")
  eq(editor:wait("return vim.fn.line('.') == 2"), true)
end

T["opens the files and read-only patch of a commit"] = function()
  local head = git("rev-parse", "HEAD")
  editor:input(" gl")
  await_count("git_log", 3)
  choose("git_log", "Add HTTP route")
  editor:input("<A-f>")
  await_count("iara_git_commit", 1)
  eq(
    picker_lua("iara_git_commit", "return picker:current().file"),
    "service.go"
  )
  editor:input("<CR>")
  wait_for_tab()
  eq(editor:lua("return vim.bo.filetype"), "diff")
  eq(editor:lua("return vim.bo.modifiable"), false)
  eq(git("rev-parse", "HEAD"), head)
end

T["opens the file diff at its historical path"] = function()
  editor:input(" gf")
  await_count("git_log_file", 3)
  eq(
    picker_lua(
      "git_log_file",
      [[
    local config = vim.api.nvim_win_get_config(picker.input.win.win)
    return type(config.title) == "table" and picker.preview.win:valid()
  ]]
    ),
    true
  )
  choose("git_log_file", "fixture")
  editor:input("<CR>")
  local diff = patch_text()
  eq(diff:find("old.go", 1, true) ~= nil, true)
  eq(diff:find("first", 1, true) ~= nil, true)
  eq(diff:find("clean.txt", 1, true), nil)
  editor:input("q")
  eq(editor:wait("return #vim.api.nvim_list_tabpages() == 1"), true)
end

T["compares a renamed revision with unsaved edits"] = function()
  editor:lua("vim.api.nvim_set_current_line('unsaved edit')")
  editor:input(" gf")
  await_count("git_log_file", 3)
  choose("git_log_file", "fixture")
  editor:input("<A-d>")
  wait_for_tab()
  eq(
    editor:lua([=[
    local windows = vim.api.nvim_tabpage_list_wins(0)
    local left = vim.api.nvim_win_get_buf(windows[1])
    local right = vim.api.nvim_win_get_buf(windows[2])
    return {
      vim.api.nvim_buf_get_lines(left, 0, 1, false)[1],
      vim.api.nvim_buf_get_lines(right, 0, 1, false)[1],
      vim.wo[windows[1]].diff and vim.wo[windows[2]].diff,
    }
  ]=]),
    { "unsaved edit", "first", true }
  )
end

T["maps a visual line range back to the committed file"] = function()
  editor:lua([[
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "unsaved line" })
    vim.api.nvim_win_set_cursor(0, {2, 0})
  ]])
  editor:input("Vj gL")
  await_count("git_log_line", 2)
  local log = picker_lua(
    "git_log_line",
    [[
    local result = {}
    for _, item in ipairs(picker:items()) do result[item.msg] = true end
    return result
  ]]
  )
  eq(log["Add HTTP route"], true)
  eq(log.fixture, true)
end

T["compares committed changes against a tag"] = function()
  write("service.go", "worktree only\nkeep\nNewServeMux()")
  editor:input(" gB")
  await_count("iara_git_refs", 3)
  choose("iara_git_refs", "review-base")
  eq(picker_lua("iara_git_refs", "return picker:current().kind"), "branch")
  choose("iara_git_refs", "base-fixture")
  editor:input("<CR>")
  local code = PICKER:format("iara_git_comparison")
    .. [[
    if not picker then return false end
    for _, item in ipairs(picker:items()) do
      if item.diff:find("+latest", 1, true) then return true end
    end
    return false
  ]]
  eq(editor:wait(code, 5000), true)
  eq(
    picker_lua(
      "iara_git_comparison",
      [[
    for _, item in ipairs(picker:items()) do
      if item.diff:find("worktree only", 1, true) then return false end
    end
    return true
  ]]
    ),
    true
  )
end

T["previews and opens the line history before a rename"] = function()
  editor:input(" gL")
  await_count("git_log_line", 2)
  choose("git_log_line", "fixture")
  await_preview("git_log_line", "first")
  eq(picker_lua("git_log_line", "return picker:current().path"), "old.go")
  editor:input("<CR>")
  local diff = patch_text()
  eq(diff:find("first", 1, true) ~= nil, true)
  eq(diff:find("keep", 1, true), nil)
end

T["finds a commit by its full object ID"] = function()
  local head = vim.trim(git("rev-parse", "HEAD"))
  editor:input(" gl")
  await_count("git_log", 3)
  editor:input("i" .. head)
  await_count("git_log", 1)
  eq(picker_lua("git_log", "return picker:current().commit"), head)
end

T["a stale diff resolution cannot open a different result"] = function()
  write("service.go", "staged service change")
  write("clean.txt", "staged clean change")
  git("add", "--", "service.go", "clean.txt")
  editor:input(" gd")
  await_count("git_diff", 2)
  local stayed = picker_lua(
    "git_diff",
    [[
    local revision = require("iara.features.git_revision")
    local original = revision.read
    local finished
    revision.read = function(_, _, done) finished = done end
    picker:action("confirm")
    revision.read = original
    assert(finished)
    local confirmed = picker:current().file
    picker.list:move(1, false, true)
    assert(picker:current().file ~= confirmed)
    finished("baseline")
    return not picker.closed
  ]]
  )
  eq(stayed, true)
end

T["previews a literal rename and opens a removed file as a patch"] = function()
  git("mv", "clean.txt", "AB old.txt")
  git("commit", "-qm", "Move the fixture")
  git("mv", "AB old.txt", "renamed[1].txt")
  editor:input(" gS")
  await_count("git_status", 1)
  await_preview("git_status", "AB old.txt -> renamed[1].txt")
  editor:input("q")
  git("reset", "--quiet", "HEAD", "--", "AB old.txt", "renamed[1].txt")
  editor:input(" gS")
  await_count("git_status", 2)
  choose("git_status", "AB old.txt")
  await_preview("git_status", "clean")
  editor:input("<CR>")
  wait_for_tab()
  eq(editor:lua("return vim.bo.filetype"), "diff")
  eq(editor:lua("return vim.bo.readonly"), true)
end

T["jumps to a staged change after disk and buffer insertions"] = function()
  write("service.go", "staged\nkeep\nNewServeMux()")
  git("add", "--", "service.go")
  write("service.go", "on disk\nstaged\nkeep\nNewServeMux()")
  editor:lua([[
    vim.cmd("edit!")
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "in buffer" })
  ]])
  editor:input(" gd")
  await_count("git_diff", 2)
  eq(
    picker_lua(
      "git_diff",
      [[
    for i, item in ipairs(picker:items()) do
      if item.staged then
        picker.list:move(i, true)
        return true
      end
    end
    return false
  ]]
    ),
    true
  )
  editor:input("<CR>")
  eq(editor:wait("return vim.fn.line('.') == 3"), true)
  eq(editor:lua("return vim.fn.getline('.')"), "staged")
end

T["renders additions and removals on the editor background"] = function()
  editor:input(" gl")
  await_count("git_log", 3)
  choose("git_log", "Add HTTP route")
  await_preview("git_log", "NewServeMux()")
  editor:input("<CR>")
  local diff = patch_text()
  eq(diff:find("NewServeMux()", 1, true) ~= nil, true)
  eq(
    editor:lua([[
    local api = vim.api
    local ns = api.nvim_get_hl_ns({ winid = 0 })
    local expected = {
      NormalFloat = 'Normal',
      SnacksDiffContext = 'Normal',
      SnacksDiffAdd = 'Added',
      SnacksDiffDelete = 'Removed',
      SnacksDiffAddLineNr = 'Added',
      SnacksDiffDeleteLineNr = 'Removed',
    }
    for group, link in pairs(expected) do
      if api.nvim_get_hl(ns, { name = group }).link ~= link then
        return false
      end
    end
    local marks = api.nvim_get_namespaces()['iara.git.patch']
    local found = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(0, marks,
        0, -1, { details = true })) do
      local hl = mark[4].hl_group
      if type(hl) == 'string' then found[hl] = true end
    end
    return found.SnacksDiffAdd and found.SnacksDiffDelete
  ]]),
    true
  )
end

local function branch_fixture()
  local current = vim.trim(git("branch", "--show-current"))
  write("service.go", "local Needle(1):2")
  git("commit", "-qam", "Add local match")
  git("switch", "-qc", "review-snapshot")
  write("service.go", "branch only")
  write("branch:file.txt", "line one\nremote Needle(1):2")
  git("add", ".")
  git("commit", "-qm", "Add branch match")
  git("update-ref", "refs/remotes/origin/review-snapshot", "HEAD")
  git(
    "symbolic-ref",
    "refs/remotes/origin/HEAD",
    "refs/remotes/origin/review-snapshot"
  )
  git("switch", "-q", current)
  return current
end

T["finds literal text in multiple branch snapshots"] = function()
  local branch = branch_fixture()
  editor:lua("vim.cmd('IaraGitGrep Needle(1):2')")
  await_count("iara_git_branches", 2)
  choose("iara_git_branches", "branch:file.txt")
  await_preview("iara_git_branches", "remote Needle(1):2")
  eq(
    picker_lua("iara_git_branches", "return picker:current().branches"),
    "review-snapshot · origin/review-snapshot"
  )
  editor:input("<CR>")
  wait_for_tab()
  eq(editor:lua("return vim.fn.getline('.')"), "remote Needle(1):2")
  eq(editor:lua("return vim.fn.line('.')"), 2)
  eq(editor:lua("return vim.bo.readonly"), true)
  eq(vim.trim(git("branch", "--show-current")), branch)
end

T["searches patches with literal punctuation"] = function()
  editor:input(" g/")
  await_count("git_log", 0)
  editor:input("iNewServeMux()")
  await_count("git_log", 1)
  eq(picker_lua("git_log", "return picker:current().msg"), "Add HTTP route")
  editor:input("<CR>")
  eq(patch_text():find("NewServeMux()", 1, true) ~= nil, true)
end

T["updates branch results as the query is typed"] = function()
  editor:input(" gG")
  await_count("iara_git_branches", 0)
  editor:input("iNewServeMux()")
  await_count("iara_git_branches", 1)
  editor:input("!")
  await_count("iara_git_branches", 0)
end

T["shows unresolved conflicts in status and hunk previews"] = function()
  local branch = vim.trim(git("branch", "--show-current"))
  git("switch", "-qc", "merge-side")
  write("service.go", "branch version\nkeep\nNewServeMux()")
  git("commit", "-qam", "Change on side branch")
  git("switch", "-q", branch)
  write("service.go", "main version\nkeep\nNewServeMux()")
  git("commit", "-qam", "Change on current branch")
  fixture.git({ "merge", "merge-side" }, repo, 1)
  editor:input(" gS")
  await_count("git_status", 1)
  eq(picker_lua("git_status", "return picker:current().status"), "UU")
  await_preview("git_status", "branch version")
  editor:input("<A-s>")
  await_count("git_status", 0)
  editor:input("q gd")
  await_count("git_diff", 1)
  eq(picker_lua("git_diff", "return picker:current().block.unmerged"), true)
  await_preview("git_diff", "main version")
  editor:input("q gS")
  await_count("git_status", 1)
  editor:input("C")
  wait_for_tab()
  eq(editor:lua("return #vim.api.nvim_tabpage_list_wins(0)"), 3)
  eq(
    editor:lua("return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]"),
    "branch version"
  )
end

T["ends diff mode when either comparison pane closes"] = function()
  editor:input(" gf")
  await_count("git_log_file", 3)
  choose("git_log_file", "fixture")
  editor:input("<A-d>")
  wait_for_tab()
  editor:lua([[
    local left = vim.api.nvim_tabpage_list_wins(0)[1]
    vim.api.nvim_win_close(left, false)
  ]])
  eq(editor:wait("return not vim.wo.diff"), true)
  eq(editor:lua("return vim.bo.readonly"), true)
end

return T
