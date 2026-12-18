--- Global mappings that need no plugin.
---
--- Plugin mappings live in their lazy.nvim specs (`keys`), buffer-local
--- ones at their FileType/LspAttach owner. `config.keymaps` maps
--- "<mode> <lhs>" to `false` (remove an Iara default) or
--- `{ rhs, desc = string? }` (add or replace). An invalid entry is
--- reported once and the default for that key, if any, is kept.
--- See contracts.md, sections 3 and 13.
local M = {}

---Move focus like Ctrl-w.
function M.move_window(direction, count)
  vim.cmd.wincmd({ args = { direction }, count = count or 1 })
end

local function window_mapping(direction, name)
  return {
    function()
      M.move_window(direction, vim.v.count1)
    end,
    desc = "Go to " .. name .. " window",
  }
end

local DELIMITER_PAIRS = {
  ["{"] = "}",
  ["("] = ")",
  ["["] = "]",
  ['"'] = '"',
  ["'"] = "'",
  ["`"] = "`",
}

local function pair_position()
  if
    vim.bo.buftype == ""
    and vim.bo.modifiable
    and vim.fn.mode() == "i"
    and vim.fn.pumvisible() == 0
  then
    return vim.api.nvim_get_current_line(), vim.fn.col(".")
  end
end

local function is_escaped(line, col)
  local before = col - 1
  while before > 0 and line:sub(before, before) == "\\" do
    before = before - 1
  end
  return (col - 1 - before) % 2 == 1
end

local function quote_action(line, col, quote)
  if is_escaped(line, col) then
    return quote
  end
  if line:sub(col, col) == quote then
    return "<C-g>U<Right>"
  end
  -- Consecutive quotes can be fences or triple-quoted strings.
  if col > 1 and line:sub(col - 1, col - 1) == quote then
    return quote
  end
  -- An apostrophe after a word is common in prose.
  if quote == "'" and vim.fn.match(line:sub(1, col - 1), [[\k$]]) >= 0 then
    return quote
  end
end

local function open_pair(open, close)
  local line, col = pair_position()
  if not line then
    return open
  end
  if open == close then
    local action = quote_action(line, col, open)
    if action then
      return action
    end
  end
  -- Pair at the end of a line or before whitespace and delimiters.
  if not line:sub(col, col):match("[^%s%)%]%},;]") then
    return open .. close .. "<C-g>U<Left>"
  end
  return open
end

local function close_pair(close)
  local line, col = pair_position()
  if line and line:sub(col, col) == close then
    return "<C-g>U<Right>"
  end
  return close
end

local function backspace()
  local line, col = pair_position()
  if line and col > 1 then
    local open = line:sub(col - 1, col - 1)
    local close = line:sub(col, col)
    if
      DELIMITER_PAIRS[open] == close
      and (open ~= close or not is_escaped(line, col - 1))
    then
      return "<BS><Del>"
    end
  end
  return "<BS>"
end

local function git_mapping(action, desc)
  return {
    function()
      require("iara.features.git")[action]()
    end,
    desc = desc,
  }
end

local function guard_comments()
  local ok, comment = pcall(require, "vim._comment")
  if not ok or type(comment.operator) ~= "function" then
    return
  end
  local operator = comment.operator
  comment.operator = function(kind)
    -- Dot-repeat calls the operator directly. Check when its range is ready.
    if kind and not vim.bo.modifiable then
      return ""
    end
    return operator(kind)
  end
end

---@class IaraKeymap
---@field [1] string|function Right-hand side.
---@field desc string?

---@type table<string, IaraKeymap>
M.DEFAULTS = {
  ["n <leader>ws"] = { "<cmd>IaraSave<CR>", desc = "Save workspace" },
  ["n <leader>wr"] = { "<cmd>IaraResume<CR>", desc = "Restore workspace" },
  ["n <leader>p"] = { "<cmd>IaraFind<CR>", desc = "Universal search" },
  ["i <BS>"] = { backspace, expr = true, desc = "Delete an empty pair" },
  ["n <Esc>"] = { "<cmd>nohlsearch<CR>", desc = "Clear search highlight" },
  ["n ;"] = { ":", desc = "Enter command line" },
  ["n <C-s>"] = { "<cmd>write<CR>", desc = "Save file" },
  ["n <C-h>"] = window_mapping("h", "left"),
  ["n <C-j>"] = window_mapping("j", "lower"),
  ["n <C-k>"] = window_mapping("k", "upper"),
  ["n <C-l>"] = window_mapping("l", "right"),
  ["n <Tab>"] = { "<cmd>bnext<CR>", desc = "Next buffer" },
  ["n <S-Tab>"] = { "<cmd>bprevious<CR>", desc = "Previous buffer" },
  ["n <leader>x"] = { "<cmd>bdelete<CR>", desc = "Close buffer" },
  ["n <leader>b"] = { "<cmd>enew<CR>", desc = "New buffer" },
  ["n <leader>n"] = { "<cmd>set number!<CR>", desc = "Toggle line numbers" },
  ["n <leader>rn"] = {
    "<cmd>set relativenumber!<CR>",
    desc = "Toggle relative numbers",
  },
  ["n <leader>/"] = { "gcc", desc = "Toggle comment", remap = true },
  ["x <leader>/"] = { "gc", desc = "Toggle comment", remap = true },
  ["n <leader>gS"] = git_mapping("status", "Git changes"),
  ["n <leader>gd"] = git_mapping("diff", "Git diffs"),
  ["n <leader>gl"] = git_mapping("history", "Git history"),
  ["n <leader>gf"] = git_mapping("file_history", "Git file history"),
  ["n <leader>gL"] = git_mapping("line_history", "Git line history"),
  ["x <leader>gL"] = git_mapping("line_history", "Git selection history"),
  ["n <leader>gB"] = git_mapping("compare", "Compare Git branches and tags"),
  ["n <leader>gG"] = git_mapping("branch_search", "Search Git branches"),
  ["n <leader>g/"] = git_mapping("search", "Search Git patches"),
  ["n <leader>?"] = { "<cmd>IaraKeys<CR>", desc = "Keyboard shortcuts" },
  ["x <leader>?"] = { "<cmd>IaraKeys<CR>", desc = "Keyboard shortcuts" },
  ["n <leader>th"] = { "<cmd>IaraTheme<CR>", desc = "Themes" },
  ["n <leader>wK"] = { "<cmd>IaraKeys<CR>", desc = "Keyboard shortcuts" },
  ["n <leader>ul"] = {
    function()
      require("iara.core.lsp").toggle()
    end,
    desc = "Toggle language servers",
  },
  ["n <leader>sd"] = {
    function()
      vim.diagnostic.setloclist()
    end,
    desc = "Diagnostics to location list",
  },
}

for open, close in pairs(DELIMITER_PAIRS) do
  M.DEFAULTS["i " .. open] = {
    function()
      return open_pair(open, close)
    end,
    expr = true,
    desc = "Insert " .. open .. close,
  }
  if open ~= close then
    M.DEFAULTS["i " .. close] = {
      function()
        return close_pair(close)
      end,
      expr = true,
      desc = "Close or skip " .. close,
    }
  end
end

---@class IaraResolvedKeymap
---@field mode string
---@field lhs string
---@field rhs string|function
---@field opts table

---Split "<mode> <lhs>" into its parts.
---@return string|nil mode, string|nil lhs
local function parse_key(key)
  if type(key) ~= "string" then
    return nil
  end
  return key:match("^(%a+) (%S.*)$")
end

---@return string|nil problem
local function entry_problem(key, value)
  if not parse_key(key) then
    return ("keymaps key %s is not '<mode> <lhs>'"):format(vim.inspect(key))
  end
  if value == false then
    return nil
  end
  local rhs = type(value) == "table" and value[1]
  local valid = (type(rhs) == "string" or type(rhs) == "function")
    and (value.desc == nil or type(value.desc) == "string")
  if not valid then
    return ("keymaps[%q] must be false or { rhs, desc = string }"):format(key)
  end
end

---Merge `user` over the defaults. Invalid user entries are dropped (the
---default stays) and returned as problems.
---@param user table<string, any>|nil
---@return IaraResolvedKeymap[] keymaps Sorted by key.
---@return string[] problems
function M.resolve(user)
  local merged = vim.deepcopy(M.DEFAULTS)
  local problems = {}
  for key, value in pairs(user or {}) do
    local problem = entry_problem(key, value)
    if problem then
      table.insert(problems, problem)
    else
      merged[key] = value or nil
    end
  end
  local keys = vim.tbl_keys(merged)
  table.sort(keys)
  local resolved = {}
  for _, key in ipairs(keys) do
    local mode, lhs = parse_key(key)
    local opts = vim.deepcopy(merged[key])
    local rhs = table.remove(opts, 1)
    table.insert(resolved, { mode = mode, lhs = lhs, rhs = rhs, opts = opts })
  end
  table.sort(problems)
  return resolved, problems
end

local function workspace_commands()
  local function workspace()
    return require("iara.features.workspace")
  end
  vim.api.nvim_create_user_command("IaraSave", function()
    workspace().save()
  end, { desc = "Save the current workspace" })
  vim.api.nvim_create_user_command("IaraResume", function()
    workspace().resume()
  end, { desc = "Restore the last workspace in a new tab" })
  vim.api.nvim_create_user_command("IaraFind", function(args)
    require("iara.features.universal").open(args.args)
  end, { nargs = "*", desc = "Search files, text, symbols and commands" })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    callback = function()
      if #vim.api.nvim_list_uis() > 0 then
        workspace().save(true)
      end
    end,
  })
end

local did_setup = false

---Define the default mappings merged with `config.keymaps`, once.
---@param config table Composed configuration.
function M.setup(config)
  if did_setup then
    return
  end
  did_setup = true
  guard_comments()
  workspace_commands()
  vim.api.nvim_create_user_command("IaraKeys", function(args)
    require("iara.features.keymap_help").open(args.args)
  end, { nargs = "*", desc = "Show a searchable keyboard shortcut guide" })
  vim.api.nvim_create_user_command("IaraGitGrep", function(args)
    require("iara.features.git").branch_search(args.args)
  end, { nargs = "*", desc = "Search text across Git branches" })
  local user = type(config) == "table" and config.keymaps or nil
  if user ~= nil and type(user) ~= "table" then
    vim.notify("Iara: keymaps must be a table", vim.log.levels.ERROR)
    user = nil
  end
  local keymaps, problems = M.resolve(user)
  for _, problem in ipairs(problems) do
    vim.notify("Iara: " .. problem, vim.log.levels.ERROR)
  end
  for _, map in ipairs(keymaps) do
    local ok, err = pcall(vim.keymap.set, map.mode, map.lhs, map.rhs, map.opts)
    if not ok then
      local text = "Iara: cannot map %s %s: %s"
      vim.notify(text:format(map.mode, map.lhs, err), vim.log.levels.ERROR)
    end
  end
end

return M
