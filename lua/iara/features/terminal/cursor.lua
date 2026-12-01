---Place the Normal-mode cursor at the shell's latest visible output.
local M = {}

local api = vim.api

local function last_text(bufnr, height)
  local last = api.nvim_buf_line_count(bufnr)
  local first = math.max(0, last - height - 2)
  local lines = api.nvim_buf_get_lines(bufnr, first, last, false)
  for index = #lines, 1, -1 do
    if lines[index]:find("%S") then
      return { first + index, #lines[index] }
    end
  end
end

---On a newly shown side panel, wait for the first output if necessary.
---Leave the cursor alone once the user moves it or leaves Normal mode.
---@param win integer The focused terminal window.
function M.place(win)
  local bufnr = api.nvim_win_get_buf(win)
  local initial = api.nvim_win_get_cursor(win)
  local height = api.nvim_win_get_height(win)

  local function active()
    return api.nvim_get_current_win() == win
      and api.nvim_get_current_buf() == bufnr
      and api.nvim_get_mode().mode == "nt"
      and vim.deep_equal(api.nvim_win_get_cursor(win), initial)
  end

  if not active() then
    return
  end
  local position = last_text(bufnr, height)
  if position then
    api.nvim_win_set_cursor(win, position)
    return
  end
  api.nvim_buf_attach(bufnr, false, {
    on_lines = function()
      if not active() then
        return true
      end
      local prompt = last_text(bufnr, height)
      if prompt then
        vim.schedule(function()
          if active() then
            api.nvim_win_set_cursor(win, last_text(bufnr, height) or prompt)
          end
        end)
        return true
      end
    end,
  })
end

return M
