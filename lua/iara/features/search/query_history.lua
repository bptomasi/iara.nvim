--- Remember only user queries and filters, never result sets or file lists.
local state = require("iara.core.state")
local M = {}

local function read(cwd)
  local data = state.read("search", cwd)
  return data and data.entries or {}
end

function M.save(cwd, request)
  if not cwd or not request.query or request.query == "" or request.within then
    return
  end
  local previous = read(cwd)
  if vim.deep_equal(previous[1], request) then
    return
  end
  local entries = vim.tbl_filter(function(entry)
    return not vim.deep_equal(entry, request)
  end, previous)
  table.insert(entries, 1, request)
  local ok, err = state.write("search", cwd, {
    entries = vim.list_slice(entries, 1, 20),
  })
  if not ok then
    vim.notify("Iara search: " .. err, vim.log.levels.WARN)
  end
end

function M.open(first)
  local cwd = vim.fn.getcwd()
  local entries = read(cwd)
  local function choose(entry)
    if entry then
      return require("iara.features.search").open(entry, cwd)
    end
  end
  if #entries == 0 then
    return vim.notify("Iara: no search to resume", vim.log.levels.INFO)
  end
  if first then
    return choose(entries[1])
  end
  vim.ui.select(entries, {
    prompt = "Recent searches",
    format_item = function(entry)
      return (entry.mode or "search") .. "  ·  " .. entry.query
    end,
  }, choose)
end

return M
