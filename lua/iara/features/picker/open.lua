--- Open a picker location in a window (extracted from the search UI,
--- task S8). Pickers that list files or locations, such as search (S6)
--- and the structured key search (D4), share it. See contracts.md,
--- section 9.6.
local M = {}

local BOM = "\239\187\191"

---@class IaraPickerLocation
---@field path string? Absolute file path, taken literally: spaces, `%`,
---  and newlines need no escaping.
---@field bufnr integer? Buffer to show instead of `path`.
---@field row integer? Zero-based line. Nil opens without moving the
---  cursor (a file name has no location).
---@field col integer? Zero-based byte column; default 0.
---@field disk_bytes boolean? `col` counts a UTF-8 BOM on line 0, as
---  ripgrep `--encoding none` does; Neovim strips the BOM.

local function disk_has_bom(path)
  local file = path and path ~= "" and io.open(path, "rb")
  if not file then
    return false
  end
  local head = file:read(#BOM)
  file:close()
  return head == BOM
end

---Whether line 0 of the buffer lacks the BOM the file starts with.
---A loaded buffer shows whether Neovim stripped it (`++bin` keeps it);
---a file not loaded yet will be read with the BOM stripped.
local function bom_stripped(bufnr, path)
  if not (bufnr and vim.api.nvim_buf_is_loaded(bufnr)) then
    return disk_has_bom(path)
  end
  local first = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] or ""
  if first:sub(1, #BOM) == BOM then
    return false
  end
  return vim.bo[bufnr].bomb or disk_has_bom(path)
end

-- Use exact names. bufnr() would treat a path as a pattern.
local function loaded_paths()
  local paths = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      paths[vim.api.nvim_buf_get_name(buf)] = buf
    end
  end
  return paths
end

-- Quickfix passes a cache scoped to one synchronous export. A jump
-- already knows its target buffer and needs no index or retained state.
local function disk_offset(location, cache)
  local buf, path = location.bufnr, location.path
  if buf then
    path = path or vim.api.nvim_buf_get_name(buf)
    return bom_stripped(buf, path) and #BOM or 0
  end
  cache = cache or {}
  cache.buffers = cache.buffers or loaded_paths()
  cache.offsets = cache.offsets or {}
  if not cache.offsets[path] then
    local stripped = bom_stripped(cache.buffers[path], path)
    cache.offsets[path] = stripped and #BOM or 0
  end
  return cache.offsets[path]
end

---Byte column of `location` in the text Neovim shows for its file: a
---disk-byte column on line 0 loses the BOM Neovim strips. The picker
---jump and the quickfix export both convert through it.
---@param location IaraPickerLocation
---@param col integer? Column to convert instead of `location.col`.
---@param cache table? Shared only within one synchronous export.
---@return integer column Zero-based, never negative.
function M.buffer_column(location, col, cache)
  local column = col or location.col or 0
  if not location.disk_bytes or location.row ~= 0 or column == 0 then
    return column
  end
  return math.max(column - disk_offset(location, cache), 0)
end

local function target_buffer(location)
  if location.bufnr == 0 then
    return vim.api.nvim_get_current_buf()
  end
  if location.bufnr then
    return location.bufnr
  end
  if type(location.path) ~= "string" or location.path == "" then
    error("picker.open: location needs a path or a bufnr", 3)
  end
  -- bufadd() takes the name literally, unlike :edit.
  local bufnr = vim.fn.bufadd(location.path)
  vim.bo[bufnr].buflisted = true
  return bufnr
end

local SPLIT_COMMANDS = {
  split = "sbuffer",
  vsplit = "vertical sbuffer",
  tabnew = "tab sbuffer",
}

local function show_buffer(bufnr, command)
  local open = SPLIT_COMMANDS[command]
  if command and not open then
    vim.cmd(command)
  end
  -- These commands let Neovim ask about swapfiles and close a rejected split.
  local ok, err = pcall(vim.cmd, ("hide %s %d"):format(open or "buffer", bufnr))
  if not ok then
    local message = tostring(err)
    local canceled = message:find(":E325:", 1, true)
      or message:match("Vim:Interrupt$")
      or message:match("Keyboard interrupt$")
    if not canceled then
      error(err, 0)
    end
    return false
  end
  return vim.api.nvim_get_current_buf() == bufnr
end

---Show the location in the current window, after an optional window
---command, and record the jump. With a `row`, the cursor goes to that
---line (clamped to the buffer) and byte column.
---@param location IaraPickerLocation
---@param command string? Run first, for example "split", "vsplit",
---  or "tabnew".
---@return integer|nil bufnr Nil when opening was canceled.
function M.jump(location, command)
  local bufnr = target_buffer(location)
  vim.cmd("normal! m'")
  if not show_buffer(bufnr, command) then
    return nil
  end
  if location.row == nil then
    return bufnr
  end
  local last = vim.api.nvim_buf_line_count(bufnr)
  local line = math.min(location.row + 1, last)
  local column = M.buffer_column(vim.tbl_extend("force", location, {
    bufnr = bufnr,
  }))
  pcall(vim.api.nvim_win_set_cursor, 0, { line, column })
  return bufnr
end

return M
