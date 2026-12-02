--- Show a local command suggestion below the Ask AI composer.
local float = require("iara.core.float")
local ui = require("iara.core.ui")
local api = vim.api
local M = { COMMAND = "/model" }

local ns = api.nvim_create_namespace("IaraAskSlash")
local description = "   Model and thinking effort"
local keys = { { "Tab", "complete" }, { "⏎", "open" } }

---Whether the draft matches the beginning of the model command.
function M.matches(text)
  return text:sub(1, 1) == "/" and vim.startswith(M.COMMAND, text)
end

---Remove the suggestion without changing focus or the draft.
function M.close(popup)
  local win = popup.slash_win
  popup.slash_win = nil
  if win and api.nvim_win_is_valid(win) then
    api.nvim_win_close(win, true)
  end
end

local function draw(win, width)
  local buf = api.nvim_win_get_buf(win)
  local command = "  " .. M.COMMAND
  local hints = width >= 54 and float.footer(keys, width) or {}
  local line =
    float.truncate(command .. description, width - float.width(hints))
  api.nvim_buf_set_lines(buf, 0, -1, false, { line })
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_set_extmark(buf, ns, 0, 0, {
    end_col = math.min(#line, #command),
    hl_group = "IaraAskQuestion",
  })
  if #hints > 0 then
    api.nvim_buf_set_extmark(buf, ns, 0, 0, {
      virt_text = hints,
      virt_text_pos = "right_align",
    })
  end
end

---Keep a visible suggestion aligned to the composer after it moves.
function M.place(popup)
  local win = popup.slash_win
  if win and api.nvim_win_is_valid(win) then
    local config = float.below(popup.input_win, 1)
    api.nvim_win_set_config(win, config)
    draw(win, config.width)
  end
end

---Show the available command while the user types its prefix.
function M.update(popup, text)
  if
    popup.model_picker
    or not M.matches(text)
    or api.nvim_get_current_win() ~= popup.input_win
    or api.nvim_get_mode().mode:sub(1, 1) ~= "i"
  then
    return M.close(popup)
  end
  if popup.slash_win then
    return
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local config = float.below(popup.input_win, 1)
  config.style, config.focusable, config.zindex = "minimal", false, 55
  config.border = float.border(ui.ATTACHED, true)
  popup.slash_win = api.nvim_open_win(buf, false, config)
  draw(popup.slash_win, config.width)
end

return M
