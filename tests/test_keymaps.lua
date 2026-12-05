-- Global mappings and their personal customization.
local helpers = require("helpers")

local eq = MiniTest.expect.equality
local match = helpers.expect_match

local child = helpers.new_child()

---@param keymaps string Lua expression of `config.keymaps`; mixed
---tables such as `{ rhs, desc = s }` cannot cross RPC as values.
local function setup(keymaps)
  child.lua(
    "vim.g.mapleader = ' '\n"
      .. "require('iara.core.keymaps').setup({ keymaps = "
      .. keymaps
      .. " })"
  )
end

local function rhs(mode, lhs)
  return child.fn.maparg(lhs, mode)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", helpers.minimal_init })
    end,
    post_once = child.stop,
  },
})

T["defines the default mappings with descriptions"] = function()
  setup("{}")
  eq(rhs("n", "<C-S>"), "<Cmd>write<CR>")
  local map = child.fn.maparg(" x", "n", false, true)
  eq(map.desc, "Close buffer")
  eq(rhs("n", " ?"), "<Cmd>IaraKeys<CR>")
  eq(rhs("n", " wK"), "<Cmd>IaraKeys<CR>")
end

T["comment shortcuts leave the start screen alone"] = function()
  setup("{}")
  child.bo.commentstring = "-- %s"
  child.api.nvim_set_current_line("text")
  child.type_keys("gcc")
  eq(child.fn.getline(1), "-- text")
  child.lua("require('iara.core.start').open()")
  eq(child.bo.filetype, "iara-start")
  eq(child.bo.modifiable, false)
  local tick = child.api.nvim_buf_get_changedtick(0)
  child.cmd("messages clear")
  child.type_keys(".", " /", "gcc", "gcj", "Vgc<Esc>", "V /<Esc>")
  eq(child.cmd_capture("messages"), "")
  eq(child.api.nvim_buf_get_changedtick(0), tick)
end

T["comment shortcuts keep counts, selections, and dot-repeat"] = function()
  setup("{}")
  child.bo.commentstring = "-- %s"
  child.api.nvim_buf_set_lines(
    0,
    0,
    -1,
    false,
    { "one", "two", "three", "four" }
  )
  child.type_keys("2 /")
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), {
    "-- one",
    "-- two",
    "three",
    "four",
  })
  child.type_keys("2j.")
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), {
    "-- one",
    "-- two",
    "-- three",
    "-- four",
  })
  child.type_keys("ggVj /")
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), {
    "one",
    "two",
    "-- three",
    "-- four",
  })
end

T["pairs curly braces and skips existing closers in Insert mode"] = function()
  setup("{}")
  child.type_keys("i{")
  eq(child.fn.getline(1), "{}")
  eq(child.api.nvim_win_get_cursor(0), { 1, 1 })
  child.type_keys("{value}};<Esc>")
  eq(child.fn.getline(1), "{{value}};")
  child.type_keys("u")
  eq(child.fn.getline(1), "")
  child.type_keys(".")
  eq(child.fn.getline(1), "{{value}};")
end

T["pairs and skips nested parentheses and brackets"] = function()
  setup("{}")
  child.type_keys("i([")
  eq(child.fn.getline(1), "([])")
  eq(child.api.nvim_win_get_cursor(0), { 1, 2 })
  child.type_keys("value])<Esc>")
  eq(child.fn.getline(1), "([value])")
end

T["erases empty pairs and inserts literal openers before words"] = function()
  setup("{}")
  child.type_keys("i{<BS>(<BS>[<BS>word<Esc>0i{<Esc>")
  eq(child.fn.getline(1), "{word")
end

T["inserts, skips, and erases quotes and backticks"] = function()
  setup("{}")
  for _, quote in ipairs({ '"', "'", "`" }) do
    child.type_keys("i" .. quote)
    eq(child.fn.getline(1), quote:rep(2))
    eq(child.api.nvim_win_get_cursor(0), { 1, 1 })
    child.type_keys("<BS>")
    eq(child.fn.getline(1), "")
    child.type_keys(quote .. "value" .. quote .. "<Esc>")
    eq(child.fn.getline(1), quote .. "value" .. quote)
    child.cmd("enew!")
  end
end

T["preserves apostrophes, escaped quotes, and Markdown fences"] = function()
  setup("{}")
  child.type_keys("isó'")
  eq(child.fn.getline(1), "só'")
  child.type_keys([[<CR>"a\"b"<CR>"\"<BS>x"<CR>```lua<Esc>]])
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), {
    "só'",
    [["a\"b"]],
    [["\x"]],
    "```lua",
  })
end

T["brace pairing leaves special buffers and Replace mode alone"] = function()
  setup("{}")
  child.type_keys("iword<Esc>0R{<Esc>")
  eq(child.fn.getline(1), "{ord")
  child.cmd("enew!")
  child.bo.buftype = "nofile"
  child.type_keys("i{<Esc>")
  eq(child.fn.getline(1), "{")
end

T["false removes a default and a table replaces it"] = function()
  setup([[{
    ["i {"] = false,
    ["n ;"] = false,
    ["n <C-s>"] = { "<cmd>update<CR>", desc = "Save if changed" },
    ["n <leader>q"] = { "<cmd>quit<CR>", desc = "Quit" },
  }]])
  eq(rhs("i", "{"), "")
  eq(rhs("n", ";"), "")
  eq(rhs("n", "<C-S>"), "<Cmd>update<CR>")
  eq(rhs("n", " q"), "<Cmd>quit<CR>")
end

T["an invalid entry is reported and the default stays"] = function()
  setup([[{ ["n <C-s>"] = { 42 }, ["nowhere"] = false }]])
  eq(rhs("n", "<C-S>"), "<Cmd>write<CR>")
  local messages = child.cmd_capture("messages")
  match(messages, 'keymaps%["n <C%-s>"%] must be false or')
  match(messages, "keymaps key \"nowhere\" is not '<mode> <lhs>'")
end

local editor
local guide = MiniTest.new_set({
  hooks = {
    pre_once = function()
      local fixture = require("editor_fixture")
      editor = fixture.start(fixture.provisioned(), helpers.temp_dir())
    end,
    post_case = function()
      editor:lua([[
        for _, picker in ipairs(require("snacks").picker.get()) do
          picker:close()
        end
      ]])
    end,
    post_once = function()
      if editor then
        editor:stop()
      end
    end,
  },
})
T["shortcut guide"] = guide

local PICKER = [[
  local p = require("snacks").picker.get({ source = "keymaps" })[1]
  if not p then return false end
]]

local function wait_for_mappings()
  eq(
    editor:wait(PICKER .. [[
    local found = {}
    for _, item in ipairs(p:items()) do
      found[item.keys .. " " .. item.mode_name] = item.preview.text
    end
    return found["Space ff Normal"] ~= nil
      and found["Ctrl+S Normal"] ~= nil
      and found["{ Insert"] ~= nil
      and (found["zz Normal"] or ""):find("Current buffer", 1, true) ~= nil
  ]]),
    true
  )
end

guide["finds scoped, leader, and plain mappings"] = function()
  editor:lua([[
    vim.cmd.edit("guide.txt")
    vim.keymap.set("n", "zz", "<cmd>let g:guide_ran = 1<CR>", {
      buffer = 0,
      desc = "Sample scoped action",
    })
  ]])
  editor:input(" ?")
  wait_for_mappings()
  eq(
    editor:lua(PICKER .. [[
    return p:current_win() == "list" and vim.api.nvim_get_mode().mode == "n"
  ]]),
    true
  )
  editor:input("iSample scoped action")
  eq(
    editor:wait(PICKER .. [[
    local selected = p:current()
    return p:filter().pattern == "Sample scoped action"
      and selected and selected.keys == "zz"
  ]]),
    true
  )
  editor:input("<CR>")
  eq(
    editor:wait(PICKER .. [[
    return p.preview.win.win == vim.api.nvim_get_current_win()
  ]]),
    true
  )
  eq(editor:lua("return vim.g.guide_ran == nil"), true)
  editor:input("<F1>")
  eq(
    editor:wait([[return vim.bo.filetype == "help"
    and vim.fn.expand("%:t") == "index.txt"]]),
    true
  )
end

local function open_categories()
  editor:input("<C-g>")
  eq(
    editor:wait(PICKER .. [[
    local menu = vim.api.nvim_win_get_config(0)
    return vim.iter(menu.title or {}):any(function(chunk)
      return vim.trim(chunk[1]) == "Shortcut category"
    end)
  ]]),
    true
  )
  eq(
    editor:lua(PICKER .. [[
    local layer = vim.api.nvim_win_get_config(0).zindex
    return vim.iter(vim.tbl_values(p.layout.wins)):all(function(win)
      return not win:valid()
        or vim.api.nvim_win_get_config(win.win).zindex < layer
    end)
  ]]),
    true
  )
end

guide["explains built-in LSP actions in plain language"] = function()
  editor:lua("vim.cmd.enew(); vim.cmd.IaraKeys('grx')")
  eq(
    editor:wait(PICKER .. [[
    local item = p:current()
    return item and item.keys == "grx" and item.category == "LSP"
      and item.description == "Run Code Lens"
      and item.preview.text:find("server-provided action", 1, true) ~= nil
      and item.preview.text:find("vim.lsp.codelens.run()", 1, true) ~= nil
  ]]),
    true
  )
  editor:input("<CR>")
  eq(
    editor:wait(PICKER .. [[
    return p.preview.win.win == vim.api.nvim_get_current_win()
      and not vim.wo.number
  ]]),
    true
  )
  open_categories()
  editor:input("<Esc>")
  eq(
    editor:wait(PICKER .. [[
    return p.preview.win.win == vim.api.nvim_get_current_win()
      and p:filter().pattern == "grx"
  ]]),
    true
  )
  editor:input("<F1>")
  eq(editor:wait([[return vim.bo.filetype == "help"]]), true)
end

guide["lists the search pickers' Alt shortcuts with their scope"] = function()
  editor:lua("vim.cmd.enew(); vim.cmd.IaraKeys()")
  eq(
    editor:wait(PICKER .. [[
    local found = {}
    for item in p:iter() do
      if item.mode_name == "Picker" and item.category == "Files" then
        found[item.keys:lower()] = item.preview.text
      end
    end
    local ignored = found["alt+i"]
    return vim.tbl_count(found) == 8
      and ignored:find("Show or hide ignored paths", 1, true) ~= nil
      and ignored:find("Scope   Find files / Find in files", 1, true) ~= nil
      and found["alt+r"]:find("Scope   Find in files", 1, true) ~= nil
  ]]),
    true
  )
end

local function choose_category(name)
  open_categories()
  eq(
    editor:lua(
      [[
    local label = ...
    for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line:find(" " .. label .. " ", 1, true) then
        vim.api.nvim_win_set_cursor(0, { i, 0 })
        return true
      end
    end
    return false
  ]],
      { name }
    ),
    true
  )
  editor:input("<CR>")
end

guide["filters by category without clearing the query"] = function()
  editor:lua("vim.cmd.enew(); vim.cmd.IaraKeys('history')")
  eq(editor:wait(PICKER .. "return #p:items() > 0"), true)
  editor:input("i")
  eq(editor:wait([[return vim.api.nvim_get_mode().mode == "i"]]), true)
  choose_category("Git")
  eq(
    editor:wait(PICKER .. [[
    return vim.endswith(p.title, " Git")
      and p:filter().pattern == "history"
      and #p:items() > 0
      and vim.iter(p:items()):all(function(item)
        return item.category == "Git"
      end)
  ]]),
    true
  )
  choose_category("All")
  eq(
    editor:wait(PICKER .. [[
    return p.title == "Keyboard shortcuts" and p:filter().pattern == "history"
      and vim.api.nvim_get_mode().mode == "i"
  ]]),
    true
  )
  editor:input("x")
  eq(editor:wait(PICKER .. [[return p:filter().pattern == "historyx"]]), true)
  editor:input("<Esc>")
  eq(editor:wait([[return vim.api.nvim_get_mode().mode == "n"]]), true)
  open_categories()
  editor:input("<Esc>")
  eq(
    editor:wait(PICKER .. [[
    return vim.api.nvim_get_current_win() == p.input.win.win
      and vim.api.nvim_get_mode().mode == "n"
      and p:filter().pattern == "historyx"
  ]]),
    true
  )
end

guide["groups shortcuts by category"] = function()
  editor:lua("vim.cmd.enew(); vim.cmd.IaraKeys()")
  eq(
    editor:wait(PICKER .. [[
    local seen, previous = {}, nil
    if p.list:count() < 30 then return false end
    for item in p:iter() do
      local category = item.category
      if category ~= previous and seen[category] then return false end
      seen[category], previous = true, category
    end
    return seen.Editor and seen.Git and seen.Files
  ]]),
    true
  )
end

guide["shows category icons, totals, and the current filter"] = function()
  editor:lua("vim.cmd.enew(); vim.cmd.IaraKeys()")
  eq(editor:wait(PICKER .. "return p.list:count() > 30"), true)
  open_categories()
  eq(
    editor:lua(PICKER .. [[
    local categories = require("iara.features.keymap_categories")
    local count = 0
    for item in p:iter() do
      if item.category == "Git" then count = count + 1 end
    end
    local all = categories.style("All")
    local git = categories.style("Git")
    local rows = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    return rows[1]:find(all .. " All ", 1, true) ~= nil
      and rows[1]:match("●$") ~= nil
      and vim.iter(rows):any(function(row)
        return row:find(git .. " Git ", 1, true) and row:match("%d+$")
          == tostring(count)
      end)
  ]]),
    true
  )
  editor:input("<Esc>")
  eq(
    editor:wait(PICKER .. [[
    return p:current_win() == "list" and vim.api.nvim_get_mode().mode == "n"
  ]]),
    true
  )
end

return T
