---Mouse movement for the Ask AI workspace.
local api = vim.api
local M = {}

-- A second grab at the last drop position can be counted as a click
-- in the same sequence. The title still acts as the drag handle.
local CLICK_PREFIXES = { "<Left", "<2-Left", "<3-Left", "<4-Left" }

local function grip_at(popup, mouse)
  local top = api.nvim_win_get_config(popup.input_win)
  local row, col = mouse.screenrow - 1, mouse.screencol - 1
  if row ~= top.row or col < top.col or col > top.col + top.width + 1 then
    return nil
  end
  local body = api.nvim_win_get_config(popup.win)
  return {
    offset = body.row - top.row,
    grab = col - top.col,
    width = popup.footprint,
    height = body.row - top.row + body.height + 1,
  }
end

local function clamp(value, limit)
  return math.max(0, math.min(value, limit))
end

local function move(popup, grip, mouse)
  if popup.closed or not api.nvim_win_is_valid(popup.input_win) then
    return
  end
  if not api.nvim_win_is_valid(popup.win) then
    return
  end
  local rows = vim.o.lines - vim.o.cmdheight
  local row = clamp(mouse.screenrow - 1, rows - grip.height)
  local col = clamp(mouse.screencol - 1 - grip.grab, vim.o.columns - grip.width)
  local current = api.nvim_win_get_config(popup.input_win)
  if current.row == row and current.col == col then
    return
  end
  popup.anchor = { row = row, col = col }
  local side = popup.sidebar
  if side.visible and api.nvim_win_is_valid(side.win) then
    local width = api.nvim_win_get_width(popup.win)
    api.nvim_win_set_config(side.win, {
      relative = "editor",
      row = row,
      col = col + width + 1,
    })
  end
  api.nvim_win_set_config(
    popup.input_win,
    { relative = "editor", row = row, col = col }
  )
  api.nvim_win_set_config(popup.win, {
    relative = "editor",
    row = row + grip.offset,
    col = col,
  })
end

local function motion(popup)
  local latest
  return function(grip, mouse)
    local pending = latest ~= nil
    latest = { grip, mouse }
    if not pending then
      vim.schedule(function()
        local update = latest
        latest = nil
        move(popup, update[1], update[2])
      end)
    end
  end
end

local function map(buf, key, on_event)
  vim.keymap.set({ "n", "i", "x" }, key, function()
    if on_event(vim.fn.getmousepos()) then
      return ""
    end
    return key
  end, { buffer = buf, expr = true, nowait = true })
end

---Drag the workspace by its title and route clicks on sidebar entries.
---@param popup IaraAiPopup
function M.setup(popup, on_click)
  local grip
  local queue = motion(popup)
  local function press(mouse)
    grip = grip_at(popup, mouse)
    return grip ~= nil or on_click(popup, mouse)
  end
  local function drag(mouse)
    if grip then
      -- Apply only the most recent event once the mapping releases textlock.
      queue(grip, mouse)
    end
    return grip ~= nil
  end
  local function release()
    local held = grip
    grip = nil
    return held ~= nil
  end
  for _, buf in ipairs({ popup.buf, popup.input_buf, popup.sidebar.buf }) do
    for _, prefix in ipairs(CLICK_PREFIXES) do
      map(buf, prefix .. "Mouse>", press)
      map(buf, prefix .. "Drag>", drag)
      map(buf, prefix .. "Release>", release)
    end
  end
end

return M
