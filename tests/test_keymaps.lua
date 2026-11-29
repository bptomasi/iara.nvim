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

return T
