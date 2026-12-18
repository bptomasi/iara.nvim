--- Parse a single-file unified diff against the live source. Never trust
--- patch paths or invoke a command supplied by the model.
local M = {}
local api = vim.api

-- Hunk coordinates refer to two different files. Consume the original
-- once, copying untouched ranges directly into the proposed version.
local function apply(lines, result, cursor, change)
  local first = change.start
  if first < cursor or first > #lines + 1 then
    return
  end
  if change.target ~= #result + first - cursor + 1 then
    return
  end
  for i, line in ipairs(change.before) do
    if lines[first + i - 1] ~= line then
      return
    end
  end
  table.move(lines, cursor, first - 1, #result + 1, result)
  vim.list_extend(result, change.after)
  return first + #change.before
end

local function coordinate(number, count)
  return tonumber(number) + (count == "0" and 1 or 0)
end

local function hunk(rows, start)
  local number, count, target, added =
    rows[start]:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
  if not number then
    return
  end
  local change = {
    start = coordinate(number, count),
    before = {},
    after = {},
    target = coordinate(target, added),
  }
  local index = start + 1
  while rows[index] and not vim.startswith(rows[index], "@@ ") do
    local prefix = rows[index]:sub(1, 1)
    if not prefix:match("^[ +%-]$") then
      return
    end
    local line = rows[index]:sub(2)
    if prefix ~= "+" then
      table.insert(change.before, line)
    end
    if prefix ~= "-" then
      table.insert(change.after, line)
    end
    index = index + 1
  end
  if
    #change.before == (tonumber(count) or 1)
    and #change.after == (tonumber(added) or 1)
  then
    return change, index
  end
end

function M.preview(answer, file, lines)
  local patch = answer:match("```diff\r?\n(.-)\n```")
  if not patch or not file then
    return
  end
  local rows = vim.split(patch:gsub("\r\n", "\n"), "\n", { plain = true })
  local start = vim.startswith(rows[1], "diff --git ") and 2 or 1
  if vim.startswith(rows[start] or "", "index ") then
    start = start + 1
  end
  if rows[start] ~= "--- a/" .. file or rows[start + 1] ~= "+++ b/" .. file then
    return
  end
  local result, cursor, index = {}, 1, start + 2
  if not rows[index] then
    return
  end
  while rows[index] do
    local change, next_index = hunk(rows, index)
    if not change then
      return
    end
    cursor = apply(lines, result, cursor, change)
    if not cursor then
      return
    end
    index = next_index
  end
  return table.move(lines, cursor, #lines, #result + 1, result)
end

function M.open(chat, answer)
  local buf = chat.source_buf
  if
    not buf
    or not api.nvim_buf_is_loaded(buf)
    or vim.bo[buf].buftype ~= ""
  then
    return vim.notify("Ask AI: open a source file first")
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local proposed = M.preview(answer or "", chat.source_file, lines)
  if not proposed then
    return vim.notify("Ask AI: no matching unified diff for this buffer")
  end
  require("iara.features.review").open(buf, {
    { title = "AI proposal", lines = proposed },
  })
end

return M
