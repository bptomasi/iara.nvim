--- Compare two observations of the same on-disk file.
local M = {}

local function same_time(a, b)
  return a.sec == b.sec and a.nsec == b.nsec
end

function M.same(a, b)
  return a ~= nil
    and b ~= nil
    and a.dev == b.dev
    and a.ino == b.ino
    and a.size == b.size
    and same_time(a.mtime, b.mtime)
    and same_time(a.ctime, b.ctime)
end

return M
