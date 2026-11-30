-- Provisioning has one kernel lock. The JSON record describes the owner
-- and remains after interrupted runs so repair can clean up.
local common = require("bootstrap.common")
local lazy = require("iara.core.lazy")
local file_lock = require("iara.core.file_lock")
local uv = vim.uv

local M = {}
local lock_fd

local function describe_owner(record)
  local text = "pid %s, %s, started %s"
  return text:format(record.pid, record.mode, record.started)
end

local function write_owner(layout, mode)
  local record = {
    pid = uv.os_getpid(),
    host = uv.os_gethostname(),
    mode = mode,
    started = common.utc_now(),
    token = ("%d-%d"):format(uv.os_getpid(), uv.hrtime()),
  }
  local bytes = vim.json.encode(record)
  local fd, file = uv.fs_mkstemp(layout.owner .. ".XXXXXX")
  if not fd then
    common.abort("could not create owner record: " .. file)
  end
  local written, err = uv.fs_write(fd, bytes, 0)
  local closed, close_err = uv.fs_close(fd)
  if written ~= #bytes or not closed then
    uv.fs_unlink(file)
    common.abort(
      "could not write owner record: "
        .. (err or close_err or "incomplete write")
    )
  end
  local ok, rename_err = uv.fs_rename(file, layout.owner)
  if not ok then
    uv.fs_unlink(file)
    common.abort("could not publish owner record: " .. rename_err)
  end
end

local function clean_interrupted(layout, record)
  local leftovers = vim.fn.glob(layout.data .. "/iara-tmp-*", true, true)
  local records = vim.fn.glob(layout.owner .. ".*", true, true)
  vim.list_extend(leftovers, records)
  vim.list_extend(leftovers, { layout.current .. ".new" })
  vim.list_extend(leftovers, { layout.previous .. ".new" })
  leftovers = vim.tbl_filter(common.exists, leftovers)
  for _, path in ipairs(leftovers) do
    if vim.fn.delete(path, "rf") ~= 0 then
      common.abort("could not remove interrupted provisioning file " .. path)
    end
  end
  local text = "took over from an interrupted run (%s), removed: %s"
  common.say(text:format(describe_owner(record), table.concat(leftovers, ", ")))
end

local function acquire(layout, mode)
  local fd, err = file_lock.acquire(layout.data .. "/iara-provision.lock")
  if not fd then
    if err == "busy" then
      common.abort("another provisioning run owns " .. layout.data)
    end
    common.abort("could not lock the installation: " .. err)
  end
  lock_fd = fd
  local record, state = lazy.owner()
  if record and state == "live" then
    common.abort("another provisioning run owns " .. describe_owner(record))
  end
  if record then
    if mode ~= "repair" then
      local text = "an interrupted provisioning run left %s (%s). Run: %s"
      local repair = lazy.provision_command("repair")
      common.abort(text:format(layout.owner, describe_owner(record), repair))
    end
    clean_interrupted(layout, record)
  end
  write_owner(layout, mode)
end

function M.acquire(layout, mode)
  if lock_fd then
    common.abort("this process already owns the provisioning lock")
  end
  vim.fn.mkdir(layout.data, "p")
  local ok, err = pcall(acquire, layout, mode)
  if not ok then
    if lock_fd then
      uv.fs_close(lock_fd)
      lock_fd = nil
    end
    error(err, 0)
  end
end

function M.release(layout)
  if lock_fd then
    local ok, err = uv.fs_unlink(layout.owner)
    uv.fs_close(lock_fd)
    lock_fd = nil
    if not ok then
      common.say("could not remove owner record: " .. err)
    end
  end
end

return M
