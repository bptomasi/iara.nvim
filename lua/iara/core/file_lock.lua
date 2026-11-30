--- Linux advisory locks. The kernel releases them when the fd closes.
local ffi = require("ffi")
ffi.cdef("int flock(int fd, int operation);")

local uv = vim.uv
local M = {}
local SHARED = 1
local EXCLUSIVE = 2
local NONBLOCKING = 4

function M.acquire(path, shared)
  local fd, err = uv.fs_open(path, "a", 384)
  if not fd then
    return nil, err
  end
  local operation = shared and SHARED or EXCLUSIVE
  if ffi.C.flock(fd, operation + NONBLOCKING) ~= 0 then
    local failure = ffi.errno()
    uv.fs_close(fd)
    local reason = failure == 11 and "busy" or ("flock errno " .. failure)
    return nil, reason
  end
  return fd
end

return M
