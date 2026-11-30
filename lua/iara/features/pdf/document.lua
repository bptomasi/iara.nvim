--- Track the file revision shared by raster and text requests.
local version = require("iara.core.file_version")
local uv = vim.uv
local Document = {}
Document.__index = Document

local function unchanged(a, b)
  return (not a and not b) or version.same(a, b)
end

function Document:check()
  local stat = uv.fs_stat(self.path)
  if unchanged(self.stat, stat) then
    return true
  end
  if self.timer and not self.closed and not self.timer:is_active() then
    self.timer:start(
      80,
      0,
      vim.schedule_wrap(function()
        if
          not self.closed and not unchanged(self.stat, uv.fs_stat(self.path))
        then
          self.reload()
        end
      end)
    )
  end
  return false
end

function Document:close()
  self.closed = true
  for _, handle in pairs({ events = self.events, timer = self.timer }) do
    handle:stop()
    handle:close()
  end
end

function Document.new(path, reload)
  local document = setmetatable({
    path = path,
    stat = uv.fs_stat(path),
    reload = reload,
    timer = uv.new_timer(),
    events = uv.new_fs_event(),
  }, Document)
  local name = vim.fs.basename(path)
  if document.events then
    document.events:start(vim.fs.dirname(path), {}, function(err, changed)
      if not err and (not changed or changed == name) then
        document:check()
      end
    end)
  end
  return document
end

return Document
