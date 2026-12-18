--- Terminal mappings.
---
--- Normal mode gets F7 and the `Space t` group. Iara-owned terminals
--- also get F7 and window navigation during input.
--- Esc returns to Normal mode. Alt+Esc passes an Escape byte to the job.
--- Ctrl+d sends EOF from both modes.
--- A `config.keymaps` entry for the same "<mode> <lhs>" (a replacement
--- or `false`) wins over these defaults.
local M = {}
local shell_vi = require("iara.features.terminal.shell_vi")

local TO_NORMAL = [[<C-\><C-n>]]
M.EXIT_INPUT_DESC = "Leave terminal input"

---@class IaraTerminalMapping
---@field mode string
---@field lhs string
---@field action string Function name in `iara.features.terminal`.
---@field desc string

---@type IaraTerminalMapping[]
M.NORMAL = {
  {
    mode = "n",
    lhs = "<F7>",
    action = "toggle_main",
    desc = "Toggle main terminal",
  },
  {
    mode = "n",
    lhs = "<leader>tt",
    action = "toggle_main",
    desc = "Toggle main terminal",
  },
  {
    mode = "n",
    lhs = "<leader>tn",
    action = "new",
    desc = "New terminal at project root",
  },
  {
    mode = "n",
    lhs = "<leader>t-",
    action = "split_below",
    desc = "New terminal in a split below",
  },
  {
    mode = "n",
    lhs = "<leader>tl",
    action = "select",
    desc = "List terminals of all projects",
  },
  {
    mode = "n",
    lhs = "<leader>t.",
    action = "new_here",
    desc = "New terminal in file directory",
  },
  {
    mode = "n",
    lhs = "<leader>ts",
    action = "show_side",
    desc = "Main terminal at the side",
  },
  {
    mode = "n",
    lhs = "<leader>tv",
    action = "toggle_position",
    desc = "Move terminal panel bottom/side",
  },
}

---@type IaraTerminalMapping
M.TERMINAL = {
  mode = "t",
  lhs = "<F7>",
  action = "toggle_main",
  desc = "Toggle main terminal",
}

---@type table<string, any>
local user_keymaps = {}

local function user_owns(mode, lhs)
  return user_keymaps[mode .. " " .. lhs] ~= nil
end

local WINDOW_DIRECTIONS = { h = "left", j = "lower", k = "upper", l = "right" }

local function map_window_navigation(bufnr, direction, name)
  local lhs = ("<C-%s>"):format(direction)
  if user_owns("t", lhs) then
    return
  end
  vim.keymap.set("t", lhs, function()
    local target = vim.fn.winnr(direction)
    if target == 0 or target == vim.fn.winnr() then
      return lhs
    end
    local move = [[<Cmd>lua require("iara.core.keymaps").move_window(%q)<CR>]]
    return TO_NORMAL .. move:format(direction)
  end, {
    buffer = bufnr,
    desc = "Go to " .. name .. " window",
    expr = true,
  })
end

local function rhs(terminal, mapping)
  return function()
    terminal[mapping.action]()
  end
end

---Define global mappings unless `config.keymaps` names them.
---@param terminal table The `iara.features.terminal` module.
---@param keymaps table<string, any>? `config.keymaps`.
function M.setup(terminal, keymaps)
  user_keymaps = type(keymaps) == "table" and keymaps or {}
  for _, mapping in ipairs(M.NORMAL) do
    if not user_owns(mapping.mode, mapping.lhs) then
      vim.keymap.set(mapping.mode, mapping.lhs, rhs(terminal, mapping), {
        desc = mapping.desc,
      })
    end
  end
  if not user_owns("t", "<Esc>") then
    vim.keymap.set("t", "<Esc>", function()
      shell_vi.leave_input(vim.api.nvim_get_current_buf())
      return TO_NORMAL
    end, { desc = M.EXIT_INPUT_DESC, expr = true })
  end
  if not user_owns("t", "<A-Esc>") then
    vim.keymap.set("t", "<A-Esc>", "<Esc>", {
      desc = "Send Escape to the terminal",
    })
  end
end

---Let Ctrl+d send the EOF key from Normal mode in a terminal buffer.
---@param bufnr integer
function M.map_eof(bufnr)
  if user_owns("n", "<C-d>") then
    return
  end
  vim.keymap.set("n", "<C-d>", function()
    local channel = vim.bo[bufnr].channel
    if channel > 0 and vim.api.nvim_get_chan_info(channel).stream == "job" then
      vim.api.nvim_chan_send(channel, "\4")
    end
  end, { buffer = bufnr, desc = "Send Ctrl+d to the terminal" })
end

---Map controls in terminal input of one owned terminal buffer.
---@param terminal table The `iara.features.terminal` module.
---@param bufnr integer
function M.map_buffer(terminal, bufnr)
  local mapping = M.TERMINAL
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  if not user_owns(mapping.mode, mapping.lhs) then
    vim.keymap.set(mapping.mode, mapping.lhs, rhs(terminal, mapping), {
      buffer = bufnr,
      desc = mapping.desc,
    })
  end
  local record = require("iara.features.terminal.registry").for_buffer(bufnr)
  if record and record.role ~= "agent" then
    require("iara.features.terminal.output").attach(record, user_keymaps)
  end
  for direction, name in pairs(WINDOW_DIRECTIONS) do
    map_window_navigation(bufnr, direction, name)
  end
end

return M
