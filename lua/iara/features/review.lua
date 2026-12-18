--- Scratch versions share a diff tab with the actual editable buffer.
--- Changes are ordinary undoable edits. No file or index writes here.
local api = vim.api
local M = {}

local function scratch(target, version)
  vim.cmd("rightbelow vnew")
  local buf = api.nvim_get_current_buf()
  local options = vim.bo[buf]
  options.buftype, options.bufhidden = "nofile", "wipe"
  options.swapfile, options.buflisted = false, false
  options.filetype = vim.bo[target].filetype
  api.nvim_buf_set_lines(buf, 0, -1, false, version.lines)
  vim.wo.winbar = " " .. version.title .. "   ga apply · gr reject"
  vim.cmd.diffthis()
  local function action(key, command, desc)
    vim.keymap.set("n", key, function()
      if not vim.wo.diff or vim.fn.bufwinid(target) < 0 then
        return vim.notify("Iara: review target closed")
      end
      vim.cmd(command .. " " .. target)
      vim.cmd.diffupdate()
    end, { buffer = buf, desc = desc })
  end
  action("ga", "diffput", "Apply hunk to working buffer")
  action("gr", "diffget", "Reject hunk from this version")
  vim.keymap.set("n", "q", "<cmd>tabclose<CR>", { buffer = buf })
end

function M.open(target, versions)
  if not api.nvim_buf_is_loaded(target) then
    return vim.notify("Iara: source buffer was closed")
  end
  vim.cmd.tabnew()
  api.nvim_win_set_buf(0, target)
  vim.cmd.diffthis()
  for _, version in ipairs(versions) do
    scratch(target, version)
  end
  vim.cmd.diffupdate()
end

return M
