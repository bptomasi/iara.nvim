--- Local, content-free references from Ask AI answers back to their source.
local api = vim.api
local M = {}
local SEARCH_RADIUS = 120
local MAX_LINE_BYTES = 64 * 1024
local MAX_SEARCH_BYTES = 256 * 1024

local function hash(line)
  return #line <= MAX_LINE_BYTES and vim.fn.sha256(line) or nil
end

local function bytes(buf, first, last)
  return api.nvim_buf_get_offset(buf, last)
    - api.nvim_buf_get_offset(buf, first)
end

local function anchor_at(buf, row)
  if
    row < api.nvim_buf_line_count(buf)
    and bytes(buf, row, row + 1) <= MAX_LINE_BYTES + 1
  then
    return hash(api.nvim_buf_get_lines(buf, row, row + 1, true)[1])
  end
end

local function integer(value, minimum)
  return type(value) == "number"
    and value >= minimum
    and value < math.huge
    and value % 1 == 0
end

local function file_path(path)
  return type(path) == "string"
    and path:sub(1, 1) == "/"
    and not path:find("\0", 1, true)
end

local function fraction(value)
  return type(value) == "number" and value >= 0 and value <= 1
end

local function stamp(path)
  local stat = vim.uv.fs_stat(path)
  if stat then
    return ("%d:%d:%d"):format(stat.size, stat.mtime.sec, stat.mtime.nsec)
  end
end

---Record the start of a named editor selection.
function M.text(snapshot)
  if not file_path(snapshot.path) then
    return
  end
  local row, col = unpack(snapshot.range)
  return {
    kind = "text",
    path = snapshot.path,
    row = row,
    col = col,
    anchor = anchor_at(snapshot.bufnr, row),
  }
end

---Record the first page and optional text position of a PDF excerpt.
function M.pdf(buf, page, position)
  local path = api.nvim_buf_get_name(buf)
  if not file_path(path) or not require("iara.features.pdf").matches(path) then
    return
  end
  return {
    kind = "pdf",
    path = path,
    page = page,
    position = position,
    stamp = stamp(path),
  }
end

---Validate a persisted source before interpreting its path or coordinates.
function M.valid(ref)
  if type(ref) ~= "table" or not file_path(ref.path) then
    return false
  end
  if ref.kind == "text" then
    return integer(ref.row, 0) and integer(ref.col, 0)
  end
  return ref.kind == "pdf"
    and integer(ref.page, 1)
    and require("iara.features.pdf").matches(ref.path)
end

local function find_anchor(buf, row, anchor)
  if anchor_at(buf, row) == anchor then
    return row
  end
  local count = api.nvim_buf_line_count(buf)
  local first = math.max(0, row - SEARCH_RADIUS)
  local last = math.min(count, row + SEARCH_RADIUS + 1)
  if first >= last or bytes(buf, first, last) > MAX_SEARCH_BYTES then
    return
  end
  local found
  for index, line in ipairs(api.nvim_buf_get_lines(buf, first, last, false)) do
    if hash(line) == anchor then
      if found then
        return
      end
      found = first + index - 1
    end
  end
  return found
end

local function jump_text(ref, buf)
  local row = ref.anchor and find_anchor(buf, ref.row, ref.anchor)
  local col = ref.col
  if ref.anchor and not row then
    col = 0
    vim.notify(
      "Iara: the source changed. Showing the recorded line.",
      vim.log.levels.INFO
    )
  end
  local line = math.min((row or ref.row) + 1, api.nvim_buf_line_count(buf))
  local eol = vim.fn.col({ line, "$" }) - 1
  api.nvim_win_set_cursor(0, { line, math.min(col, eol) })
end

local function jump_pdf(ref)
  local position = ref.position
  if ref.stamp and ref.stamp ~= stamp(ref.path) then
    position = nil
    vim.notify(
      "Iara: the PDF changed. Showing the recorded page.",
      vim.log.levels.INFO
    )
  end
  if
    type(position) ~= "table"
    or not fraction(position.top)
    or not fraction(position.left)
  then
    position = nil
  end
  return require("iara.features.pdf.view").reveal(
    api.nvim_get_current_win(),
    ref.page,
    position
  )
end

local function source_buffer(path)
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type == "file" then
    return vim.fn.bufadd(path)
  end
  -- A named buffer can still hold the source before its first write.
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_name(buf) == path then
      return buf
    end
  end
end

local function target_window(buf, preferred)
  local tab = api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if
      api.nvim_win_get_tabpage(win) == tab
      and api.nvim_win_get_config(win).relative == ""
    then
      return win
    end
  end
  return preferred
end

local function needs_split(buf, answer_win)
  local current = api.nvim_get_current_buf()
  return api.nvim_get_current_win() == answer_win
    or (current ~= buf and vim.bo[current].modified and not vim.o.hidden)
end

---Jump to the source, preserving a saved answer window if supplied.
function M.open(ref, preferred, answer_win)
  if not M.valid(ref) then
    return nil, "this answer has no saved source location"
  end
  local buf = source_buffer(ref.path)
  if not buf then
    return nil, "the source file is unavailable: " .. vim.fn.strtrans(ref.path)
  end
  local win = target_window(buf, preferred)
  if win and api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
  local split = needs_split(buf, answer_win) and "split" or nil
  local ok, opened =
    pcall(require("iara.features.picker.open").jump, { bufnr = buf }, split)
  if not ok then
    return nil, tostring(opened)
  end
  if not opened then
    return nil, "opening the source was canceled"
  end
  vim.bo[buf].buflisted = true
  if ref.kind == "pdf" then
    return jump_pdf(ref)
  end
  jump_text(ref, buf)
  return true
end

return M
