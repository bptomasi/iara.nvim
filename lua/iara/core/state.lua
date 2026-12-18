--- Small, private JSON snapshots. Never source a session as Vimscript.
local M = {}
local uv = vim.uv

function M.path(kind, key)
  return vim.fs.joinpath(
    vim.fn.stdpath("state"),
    "workspace",
    kind,
    vim.fn.sha256(key) .. ".json"
  )
end

function M.read(kind, key)
  local path = M.path(kind, key)
  local stat = uv.fs_stat(path)
  if not stat or stat.size > 1024 * 1024 then
    return
  end
  local ok, data = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path, "b"), "\n"))
  end)
  if ok and type(data) == "table" and data.key == key then
    return data
  end
end

function M.write(kind, key, data)
  local path = M.path(kind, key)
  local dir = vim.fs.dirname(path)
  local created, reason = pcall(vim.fn.mkdir, dir, "p", 448)
  if not created then
    return nil, reason
  end
  data.key = key
  local encoded, bytes = pcall(vim.json.encode, data)
  if not encoded then
    return nil, bytes
  end
  if #bytes > 1024 * 1024 then
    return nil, "Snapshot exceeds 1 MiB"
  end
  local fd, temp = uv.fs_mkstemp(dir .. "/state-XXXXXX")
  if not fd then
    return nil, temp
  end
  local count, err = uv.fs_write(fd, bytes, 0)
  local closed, problem = uv.fs_close(fd)
  if count == #bytes and closed then
    local ok
    ok, err = uv.fs_rename(temp, path)
    if ok then
      return true
    end
  end
  uv.fs_unlink(temp)
  return nil, err or problem or "Incomplete snapshot"
end

return M
