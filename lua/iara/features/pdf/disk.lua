--- Reuse exact Poppler outputs. A private hard link makes eviction safe
--- while another viewer is reading a page.
local uv = vim.uv
local M = {}
local dir = vim.fn.stdpath("cache") .. "/pdf-pages"
local limit = 128 * 1024 * 1024
local scheduled = false
local pending, writes = {}, 0

local function trim()
  scheduled = false
  local entries = {}
  for name, kind in vim.fs.dir(dir) do
    if kind == "file" and name:match("^%x+$") then
      local path = dir .. "/" .. name
      local stat = uv.fs_stat(path)
      if stat then
        table.insert(
          entries,
          { path = path, size = stat.size, time = stat.mtime }
        )
      end
    end
  end
  table.sort(entries, function(a, b)
    if a.time.sec == b.time.sec then
      return a.time.nsec > b.time.nsec
    end
    return a.time.sec > b.time.sec
  end)
  local size = 0
  for index, entry in ipairs(entries) do
    size = size + entry.size
    if index > 64 or size > limit then
      uv.fs_unlink(entry.path)
    end
  end
end

local function name(view, page, size, format)
  local stat = view.document.stat
  if not stat then
    return
  end
  local key = table.concat({
    view.path,
    stat.dev,
    stat.ino,
    stat.size,
    stat.mtime.sec,
    stat.mtime.nsec,
    stat.ctime.sec,
    stat.ctime.nsec,
    page,
    size,
    format,
  }, "\n")
  return dir .. "/" .. vim.fn.sha256(key)
end

local function lookup(view, page, size, format)
  if size < 1024 then
    return
  end
  local cached = name(view, page, size, format)
  local stat = cached and uv.fs_lstat(cached)
  if stat and stat.type == "file" and stat.size > 0 then
    return cached, stat.size
  end
end

-- Stop a Poppler batch before a page we can already serve.
function M.batch_end(view, first, last, size, format)
  for page = first, last do
    if lookup(view, page, size, format) then
      return page - 1
    end
  end
  return last
end

-- Return bytes immediately for a link, or a cancellable copy job.
function M.link(view, page, size, format, path, done)
  local cached, bytes = lookup(view, page, size, format)
  if not cached then
    return
  end
  local linked, _, code = uv.fs_link(cached, path)
  if linked then
    return bytes
  end
  if code ~= "EXDEV" or not done then
    return
  end
  local job = {}
  function job:cancel()
    self.cancelled = true
  end
  local function finish(err)
    if err or job.cancelled then
      uv.fs_unlink(path)
      done(nil, job.cancelled)
    else
      done(bytes)
    end
  end
  if uv.fs_copyfile(cached, path, 0, vim.schedule_wrap(finish)) then
    return nil, job
  end
end

local function schedule_trim()
  if not scheduled then
    scheduled = true
    vim.defer_fn(trim, 250)
  end
end

-- Publish complete files only. Bound background I/O during rapid paging.
local function publish_copy(path, cached)
  if writes >= 2 then
    return
  end
  local fd, temp = uv.fs_mkstemp(dir .. "/pending-XXXXXX")
  if not fd then
    return
  end
  uv.fs_close(fd)
  pending[cached], writes = true, writes + 1
  local function finish(err)
    pending[cached], writes = nil, writes - 1
    if not err and uv.fs_rename(temp, cached) then
      schedule_trim()
    else
      uv.fs_unlink(temp)
    end
  end
  local request, err = uv.fs_copyfile(path, temp, 0, vim.schedule_wrap(finish))
  if not request then
    finish(err or "copy failed")
  end
end

function M.store(view, page, size, path)
  if size < 1024 then
    return
  end
  local cached = name(view, page, size, vim.fn.fnamemodify(path, ":e"))
  if not cached or pending[cached] or uv.fs_lstat(cached) then
    return
  end
  if not uv.fs_stat(dir) and not pcall(vim.fn.mkdir, dir, "p", 448) then
    return
  end
  local linked, _, code = uv.fs_link(path, cached)
  if linked then
    schedule_trim()
  elseif code == "EXDEV" then
    publish_copy(path, cached)
  end
end

return M
