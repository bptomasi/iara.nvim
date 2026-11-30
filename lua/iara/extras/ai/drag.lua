---Mouse movement and resizing for the Ask AI workspace.
local api = vim.api
local M = {}

-- A grab near the last drop can count as another click in the sequence.
local CLICK_PREFIXES = { "<Left", "<2-Left", "<3-Left", "<4-Left" }

local function grip_at(box, row, col)
  local bottom, right = box.row + box.height - 1, box.col + box.width - 1
  if
    not (row >= box.row and row <= bottom and col >= box.col and col <= right)
  then
    return
  end
  if row == box.row then
    return { box = box, grab = col - box.col }
  end
  if col == box.col or col == right or row == bottom then
    return {
      box = box,
      left = col == box.col,
      right = col == right,
      bottom = row == bottom,
    }
  end
end

local function move(popup, grip, row, col)
  local box = popup.bounds
  local rows = vim.o.lines - vim.o.cmdheight
  row = math.max(0, math.min(row, rows - box.height))
  col = math.max(0, math.min(col - grip.grab, vim.o.columns - box.width))
  if popup.bounds.row == row and popup.bounds.col == col then
    return
  end
  popup.anchor = { row = row, col = col }
  popup.bounds = vim.tbl_extend("force", box, popup.anchor)
  local side = popup.sidebar
  if side.visible and api.nvim_win_is_valid(side.win) then
    local width = api.nvim_win_get_width(popup.win)
    api.nvim_win_set_config(side.win, {
      relative = "editor",
      row = row,
      col = col + width + 1,
    })
  end
  local offset = api.nvim_win_get_height(popup.input_win) + 2
  api.nvim_win_set_config(popup.input_win, {
    relative = "editor",
    row = row,
    col = col,
  })
  api.nvim_win_set_config(popup.win, {
    relative = "editor",
    row = row + offset,
    col = col,
  })
end

local function update(popup, grip, row, col, resize)
  if
    popup.closed
    or grip.columns ~= vim.o.columns
    or grip.lines ~= vim.o.lines
    or not api.nvim_win_is_valid(popup.input_win)
    or not api.nvim_win_is_valid(popup.win)
  then
    return
  end
  if grip.grab then
    return move(popup, grip, row, col)
  end
  local box = grip.box
  local right = grip.left and box.col + box.width or nil
  local width = box.width
  if right then
    width = right - col
  elseif grip.right then
    width = col - box.col + 1
  end
  local height = grip.bottom and row - box.row + 1 or box.height
  resize(popup, width, height, box.row, box.col, right)
end

local function motion(popup, resize)
  local latest
  return function(grip, mouse)
    local pending = latest ~= nil
    latest = { grip, mouse.screenrow - 1, mouse.screencol - 1 }
    if not pending then
      vim.schedule(function()
        local event = latest
        latest = nil
        update(popup, event[1], event[2], event[3], resize)
      end)
    end
  end
end

local function hovered(popup, win)
  return win == popup.input_win or win == popup.win or win == popup.sidebar.win
end

local function watch(press, drag, release)
  local events = {}
  for _, prefix in ipairs(CLICK_PREFIXES) do
    events[vim.keycode(prefix .. "Mouse>")] = press
    events[vim.keycode(prefix .. "Drag>")] = drag
    events[vim.keycode(prefix .. "Release>")] = release
  end
  local listener = vim.on_key(function(key)
    local event = events[key]
    if event and event() then
      return ""
    end
  end)
  return function()
    vim.on_key(nil, listener)
  end
end

---Handle border gestures even when the editor or PDF keeps focus.
---@param popup IaraAiPopup
function M.setup(popup, on_click, resize)
  local grip
  local queue = motion(popup, resize)
  local function press()
    local mouse = vim.fn.getmousepos()
    grip = nil
    if not hovered(popup, mouse.winid) then
      return false
    end
    grip = grip_at(popup.bounds, mouse.screenrow - 1, mouse.screencol - 1)
    if not grip then
      return on_click(popup, mouse)
    end
    grip.columns, grip.lines = vim.o.columns, vim.o.lines
    return true
  end
  local function drag()
    if not grip then
      return false
    end
    grip.moved = true
    -- Coalesce movement until the input callback releases textlock.
    queue(grip, vim.fn.getmousepos())
    return true
  end
  local function release()
    local held = grip
    grip = nil
    if held and held.moved then
      queue(held, vim.fn.getmousepos())
    end
    return held ~= nil
  end
  return watch(press, drag, release)
end

return M
