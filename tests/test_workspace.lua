local helpers = require("helpers")
local eq = MiniTest.expect.equality
local child, editor
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child = helpers.new_child()
    end,
    post_case = function()
      child.stop()
      if editor then
        editor:stop()
        editor = nil
      end
    end,
  },
})

T["workspace restores the split and preserves a modified buffer"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/file 1", "one\ntwo\nthree\n")
  helpers.write_file(dir .. "/file 2", "example\n")
  helpers.write_file(dir .. "/hidden", "hidden file")
  local result = child.lua(
    [[
    local workspace = require("iara.features.workspace")
    vim.cmd.cd(...)
    vim.cmd("edit hidden")
    vim.cmd("edit file\\ 1")
    vim.api.nvim_win_set_cursor(0, { 2, 1 })
    vim.cmd("rightbelow vsplit file\\ 2")
    vim.api.nvim_set_current_line("dirty")
    assert(workspace.save(true))
    vim.cmd("bwipeout hidden")
    workspace.resume()
    assert(vim.fn.buflisted("hidden") == 1)
    local windows = vim.fn.winlayout()
    return { windows[1], #windows[2], vim.api.nvim_get_current_line(),
      vim.api.nvim_win_get_cursor(windows[2][1][2]), vim.bo.modified }
  ]],
    { dir }
  )
  eq(result, { "row", 2, "dirty", { 2, 1 }, true })
end

T["mentions preserve unsaved edits and reject escaping links"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/example", "from disk")
  local outside = helpers.temp_dir() .. "/outside"
  helpers.write_file(outside, "not included")
  assert(vim.uv.fs_symlink(outside, dir .. "/external"))
  local result = child.lua(
    [[
    local mentions = require("iara.extras.ai.mentions")
    vim.api.nvim_set_current_line("in memory")
    local chat = { cwd = ..., source_buf = vim.api.nvim_get_current_buf() }
    local text = assert(mentions.expand(chat, "@buffer @example"))
    local escaped = mentions.expand(chat, "@external")
    return { text:find("in memory") ~= nil, text:find("from disk") ~= nil,
      escaped == nil }
  ]],
    { dir }
  )
  eq(result, { true, true, true })
end

T["AI review accepts only matching, current hunks"] = function()
  local diff = table.concat({
    "```diff",
    "--- a/a",
    "+++ b/a",
    "@@ -1 +1,2 @@",
    "-a",
    "+one",
    "+two",
    "@@ -3 +4 @@",
    "-c",
    "+end",
    "```",
  }, "\n")
  local result = child.lua(
    [[
    local preview = require("iara.extras.ai.proposal").preview
    local original = { "a", "b", "c" }
    local diff = ...
    assert(not preview(diff, "other", original))
    assert(not preview(diff, "a", { "old", "b", "c" }))
    assert(not preview(diff:gsub("%+4", "+5"), "a", original))
    local edits = table.concat({
      "```diff", "--- a/a", "+++ b/a", "@@ -0,0 +1 @@", "+first",
      "@@ -2 +2,0 @@", "-b", "```",
    }, "\n")
    assert(vim.deep_equal(preview(edits, "a", original), {"first", "a", "c"}))
    return preview(diff, "a", original)
  ]],
    { diff }
  )
  eq(result, { "one", "two", "b", "end" })
end

T["diff edits the buffer only after explicit acceptance"] = function()
  local result = child.lua([[
    local api = vim.api
    api.nvim_set_current_line("original")
    local buf = api.nvim_get_current_buf()
    require("iara.features.review").open(buf, {
      { title = "proposal", lines = { "new" } },
    })
    assert(api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "original")
    vim.cmd("normal ga")
    return api.nvim_buf_get_lines(buf, 0, -1, false)
  ]])
  eq(result, { "new" })
end

T["project search history stays bounded and drops result lists"] = function()
  local dir = helpers.temp_dir()
  local result = child.lua(
    [[
    local history = require("iara.features.search.query_history")
    local cwd = ...
    for i = 1, 23 do history.save(cwd, { query = tostring(i) }) end
    history.save(cwd, { query = "discard", within = { "file" } })
    local entries = require("iara.core.state").read("search", cwd).entries
    return { #entries, entries[1].query, entries[20].query }
  ]],
    { dir }
  )
  eq(result, { 20, "23", "4" })
end

T["disk cache invalidates when the PDF changes"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/doc.pdf", "first")
  helpers.write_file(dir .. "/p.png", "pixels")
  local result = child.lua(
    [[
    local dir = ...
    local disk = require("iara.features.pdf.disk")
    local view = { path = dir .. "/doc.pdf", document = {} }
    view.document.stat = vim.uv.fs_stat(view.path)
    disk.store(view, 3, 2048, dir .. "/p.png")
    local bytes = disk.link(view, 3, 2048, "png", dir .. "/hit")
    vim.fn.writefile({"different"}, view.path)
    view.document.stat = vim.uv.fs_stat(view.path)
    local miss = disk.link(view, 3, 2048, "png", dir .. "/miss")
    return { bytes, miss == nil }
  ]],
    { dir }
  )
  eq(result, { 6, true })
end

T["PDF cache copies across devices and discards cancelled reads"] = function()
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/p.png", "pixels")
  child.lua(
    [[
    local dir = ...
    local disk = require("iara.features.pdf.disk")
    local path = dir .. "/p.png"
    local view = { path = path, document = { stat = vim.uv.fs_stat(path) } }
    vim.uv.fs_link = function()
      return nil, "cross-device", "EXDEV"
    end
    disk.store(view, 3, 2048, path)
    assert(vim.wait(2000, function()
      return disk.batch_end(view, 1, 4, 2048, "png") == 2
    end))
    local bytes, cancelled
    local function finish(size, stopped)
      bytes, cancelled = size, stopped
    end
    local hit = dir .. "/hit"
    local _, job = disk.link(view, 3, 2048, "png", hit, finish)
    job:cancel()
    assert(vim.wait(2000, function() return cancelled end))
    assert(not bytes and not vim.uv.fs_stat(hit))
    disk.link(view, 3, 2048, "png", hit, finish)
    assert(vim.wait(2000, function() return bytes == 6 end))
    assert(vim.fn.readfile(hit)[1] == "pixels")
  ]],
    { dir }
  )
end

T["symbol fallback finds unsaved lines beyond the first batch"] = function()
  local fixture = require("editor_fixture")
  editor = fixture.start(fixture.provisioned(), helpers.temp_dir())
  editor:lua([[
    vim.cmd.enew()
    local lines = {}
    for i = 1, 1024 do
      lines[i] = "filler"
    end
    lines[1025] = "  specialneedle"
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    _G.search = require("iara.features.universal").open("@specialneedle")
  ]])
  eq(
    editor:wait(
      [[
    local item = search:current()
    return item and item.pos[1] == 1025 and item.pos[2] == 2
  ]],
      3000
    ),
    true
  )
end

T["one search switches files, text, lines and command history"] = function()
  local fixture = require("editor_fixture")
  local dir = helpers.temp_dir()
  helpers.write_file(dir .. "/findme.txt", "one\nneedle\n")
  editor = fixture.start(fixture.provisioned(), dir)
  editor:lua([[
    vim.cmd.edit("findme.txt")
    vim.fn.histadd(":", "echo 'checking'")
    _G.search = require("iara.features.universal").open("findme")
  ]])
  local function wait_for(condition)
    local code = "local item = search:current(); return item and " .. condition
    eq(editor:wait(code, 3000), true)
  end
  local function replace(text)
    local length = editor:lua("return #search.input:get()")
    editor:input(("<BS>"):rep(length) .. text)
  end
  wait_for('item.file == "findme.txt"')
  eq(editor:wait('return vim.fn.mode() == "i"', 2000), true)
  replace("#needle")
  wait_for("item.file and item.pos and item.pos[1] == 2")
  replace(":1")
  wait_for("item.buf and item.pos[1] == 1")
  replace("!checking")
  wait_for('item.cmd and item.cmd:find("checking") ~= nil')
end

return T
