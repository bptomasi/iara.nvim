--- Local records for completed questions. The short first line is the
--- search index; the full question and answer are read only on demand.
local uv = vim.uv
local M = {}
local INDEX_BYTES = 8192
local RECORD_BYTES = 2 * 1024 * 1024

local function directory()
  return vim.fn.stdpath("state") .. "/iara/ask-history"
end

local function path(id, suffix)
  assert(id:match("^%d+%-%d+%-%w+$"), "invalid Ask AI history ID")
  return directory() .. "/" .. id .. suffix
end

local function summary(text, length)
  return vim.fn.strcharpart(vim.trim(text:gsub("%s+", " ")), 0, length)
end

local function ensure_directory(dir)
  if vim.fn.isdirectory(dir) == 0 then
    local ok, result = pcall(vim.fn.mkdir, dir, "p", 448)
    if not ok or (result ~= 1 and vim.fn.isdirectory(dir) == 0) then
      return nil, "cannot create the Ask AI history directory: " .. dir
    end
  end
  return true
end

local function write_record(dir, time, usec, bytes)
  local fd, temp = uv.fs_mkstemp(dir .. "/.pending-XXXXXX")
  if not fd then
    return nil, temp
  end
  local written, err = uv.fs_write(fd, bytes, 0)
  local closed, close_err = uv.fs_close(fd)
  if written ~= #bytes or not closed then
    uv.fs_unlink(temp)
    return nil, err or close_err or "could not write the complete answer"
  end
  local nonce = vim.fs.basename(temp):match("(%w+)$")
  local id = ("%010d%06d-%d-%s"):format(time, usec, uv.os_getpid(), nonce)
  local ok, rename_err = uv.fs_rename(temp, path(id, ".jsonl"))
  if not ok then
    uv.fs_unlink(temp)
    return nil, rename_err
  end
  return id
end

function M.save(turn, label, origin)
  local dir = directory()
  local ok, err = ensure_directory(dir)
  if not ok then
    return nil, err
  end
  local time, usec = uv.gettimeofday()
  local entry = {
    time = time,
    workspace = turn.workspace,
    source = summary(label, 240),
    backend = turn.backend,
    title = summary(turn.question, 240),
  }
  local bytes = vim.json.encode(entry)
    .. "\n"
    .. vim.json.encode({
      question = turn.question,
      answer = turn.answer,
      origin = origin,
    })
  return write_record(dir, time, usec, bytes)
end

local function read(file, limit)
  local fd, err = uv.fs_open(file, "r", 384)
  if not fd then
    return nil, err
  end
  local bytes, read_err = uv.fs_read(fd, limit, 0)
  uv.fs_close(fd)
  return bytes, read_err
end

local function json(bytes)
  if bytes then
    local ok, value = pcall(vim.json.decode, bytes)
    if ok and type(value) == "table" then
      return value
    end
  end
end

local function index(id, bytes, saved)
  local entry = json(bytes and bytes:match("^[^\n]+"))
  if
    entry
    and type(entry.title) == "string"
    and type(entry.time) == "number"
    and type(entry.source) == "string"
    and type(entry.backend) == "string"
  then
    entry.id, entry.saved = id, saved
    return entry
  end
end

local function newest_first(entries)
  table.sort(entries, function(a, b)
    return a.id > b.id
  end)
  return entries
end

function M.list()
  local scan, err, code = uv.fs_scandir(directory())
  if not scan then
    if code == "ENOENT" then
      return {}
    end
    return nil, err
  end
  local entries = {}
  while true do
    local name, kind = uv.fs_scandir_next(scan)
    if not name then
      break
    end
    local id = kind == "file" and name:match("^(%d+%-%d+%-%w+)%.jsonl$")
    if id then
      local bytes = read(path(id, ".jsonl"), INDEX_BYTES)
      local saved = uv.fs_stat(path(id, ".saved")) ~= nil
      entries[#entries + 1] = index(id, bytes, saved)
    end
  end
  return newest_first(entries)
end

local function read_async(file, limit, done)
  uv.fs_open(file, "r", 384, function(err, fd)
    if not fd then
      return done(nil, err)
    end
    uv.fs_read(fd, limit, 0, function(read_err, bytes)
      uv.fs_close(fd, function()
        done(bytes, read_err)
      end)
    end)
  end)
end

local function index_paths(scan)
  local ids, saved = {}, {}
  while true do
    local name, kind = uv.fs_scandir_next(scan)
    if not name then
      return ids, saved
    end
    if kind == "file" then
      local id, extension = name:match("^(%d+%-%d+%-%w+)%.(%w+)$")
      if extension == "jsonl" then
        ids[#ids + 1] = id
      elseif extension == "saved" then
        saved[id] = true
      end
    end
  end
end

local function read_records(dir, ids, saved, done)
  local entries, next_index, remaining = {}, 1, #ids
  if remaining == 0 then
    return done(entries)
  end
  local function next_record()
    local id = ids[next_index]
    next_index = next_index + 1
    if id then
      read_async(dir .. "/" .. id .. ".jsonl", INDEX_BYTES, function(bytes)
        entries[#entries + 1] = index(id, bytes, saved[id] == true)
        remaining = remaining - 1
        if remaining == 0 then
          done(newest_first(entries))
        else
          next_record()
        end
      end)
    end
  end
  for _ = 1, math.min(16, remaining) do
    next_record()
  end
end

---Read the searchable index without blocking the editor on file I/O.
function M.list_async(done)
  local dir = directory()
  uv.fs_scandir(dir, function(err, scan)
    if not scan then
      return done({}, err and not err:match("^ENOENT:") and err or nil)
    end
    local ids, saved = index_paths(scan)
    read_records(dir, ids, saved, done)
  end)
end

local function decode_record(bytes, err)
  if not bytes then
    return nil, err
  end
  local record = json(bytes:match("^[^\n]+\n(.*)$"))
  if
    record
    and type(record.question) == "string"
    and type(record.answer) == "string"
  then
    return record
  end
  return nil, "could not read the saved question and answer"
end

function M.read(id)
  return decode_record(read(path(id, ".jsonl"), RECORD_BYTES))
end

---Read a bounded history record, then deliver it on the editor loop.
function M.read_async(id, done)
  read_async(
    path(id, ".jsonl"),
    RECORD_BYTES,
    vim.schedule_wrap(function(...)
      done(decode_record(...))
    end)
  )
end

local function remove(file)
  local ok, err, code = uv.fs_unlink(file)
  return ok or code == "ENOENT", err
end

function M.set_saved(id, saved)
  local marker = path(id, ".saved")
  if not saved then
    return remove(marker)
  end
  if not uv.fs_stat(path(id, ".jsonl")) then
    return nil, "this answer is no longer available"
  end
  local fd, err = uv.fs_open(marker, "a", 384)
  if not fd then
    return nil, err
  end
  return uv.fs_close(fd)
end

function M.remove(id)
  local ok, err = remove(path(id, ".jsonl"))
  if not ok then
    return nil, err
  end
  return remove(path(id, ".saved"))
end

return M
