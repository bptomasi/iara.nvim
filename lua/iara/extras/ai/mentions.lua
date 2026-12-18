--- Explicit, per-question context. Never follow a path outside the workspace.
local M = {}
local api = vim.api
local uv = vim.uv
local limit = 128 * 1024

local function file(cwd, name)
  local root = uv.fs_realpath(cwd)
  local path = root and uv.fs_realpath(vim.fs.joinpath(root, name))
  if not path or not vim.fs.relpath(root, path) then
    return nil, "file unavailable or outside the workspace"
  end
  local stat = uv.fs_stat(path)
  if not stat or stat.type ~= "file" or stat.size > limit then
    return nil, "expected a regular file up to 128 KiB"
  end
  local fd, err = uv.fs_open(path, "r", 0)
  if not fd then
    return nil, err
  end
  local bytes, problem = uv.fs_read(fd, stat.size, 0)
  uv.fs_close(fd)
  if not bytes or #bytes ~= stat.size then
    return nil, problem or "file changed while reading"
  end
  return bytes
end

local function diagnostics(buf)
  local lines = {}
  for _, item in ipairs(vim.diagnostic.get(buf)) do
    table.insert(
      lines,
      ("%d:%d %s"):format(item.lnum + 1, item.col + 1, item.message)
    )
  end
  return #lines > 0 and table.concat(lines, "\n") or "No diagnostics"
end

local function context(chat, name)
  local buf = chat.source_buf
  if name == "selection" then
    if chat.payload then
      return ""
    end
    return nil, "open Ask AI with a selection"
  elseif name == "git" then
    local root = vim.fs.root(chat.cwd, ".git")
    local branch = root and require("iara.core.start").branch(root)
    local changes = vim.b[buf].gitsigns_status or ""
    return (branch or "No branch") .. " " .. changes
  elseif name == "diagnostics" then
    return diagnostics(buf)
  elseif name ~= "buffer" then
    return file(chat.cwd, name)
  end
  if vim.bo[buf].buftype ~= "" or vim.bo[buf].binary then
    return nil, "expected a text buffer"
  end
  if api.nvim_buf_get_offset(buf, api.nvim_buf_line_count(buf)) > limit then
    return nil, "buffer exceeds 128 KiB"
  end
  return table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function names(question)
  local found = {}
  local text = (" " .. question):gsub('%s@"([^"\n]+)"', function(name)
    table.insert(found, name)
    return " "
  end)
  for name in text:gmatch("%s@([^%s,;:!?%)%]}]+)") do
    table.insert(found, (name:gsub("%.$", "")))
  end
  return found
end

function M.expand(chat, question)
  if not chat.source_buf or not question:find("@", 1, true) then
    return ""
  end
  if not api.nvim_buf_is_loaded(chat.source_buf) then
    return nil, "source buffer closed"
  end
  local result, seen, size = {}, {}, 0
  for _, name in ipairs(names(question)) do
    if not seen[name] then
      seen[name] = true
      local text, err = context(chat, name)
      if not text then
        return nil, "@" .. name .. ": " .. err
      end
      size = size + #text
      if size > limit or text:find("%z") or #result >= 16 then
        return nil, "attach at most 16 text inputs totaling 128 KiB"
      end
      table.insert(result, "Context @" .. name .. "\n" .. text .. "\n")
    end
  end
  return table.concat(result, "\n")
end

return M
