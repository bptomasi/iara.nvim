--- Diff actions operate only on the explicitly selected worktree change.
local revision = require("iara.features.git_revision")
local M = {}

local function warn(err)
  vim.notify("Git: " .. err, vim.log.levels.WARN)
end

function M.stage(picker, item)
  if
    not item
    or not item.diff
    or not item.diff:find("\n@@ %-")
    or item.rename
  then
    return warn("select a regular file hunk")
  end
  local args = { "git", "apply", "--cached", "--whitespace=nowarn" }
  if item.staged then
    table.insert(args, "--reverse")
  end
  require("iara.core.proc").spawn(args, {
    cwd = item.cwd,
    timeout_ms = 10000,
    stdin = item.diff .. "\n",
    on_complete = function(result)
      if result.status ~= "exited" or result.code ~= 0 then
        return warn(vim.trim(result.stderr or result.status))
      end
      if not picker.closed then
        picker:find()
      end
    end,
  })
end

local function show(item, ours, theirs)
  local path = vim.fs.joinpath(item.cwd, item.file)
  if vim.fn.filereadable(path) ~= 1 then
    return warn("missing working file")
  end
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  require("iara.features.review").open(buf, {
    { title = "Ours", lines = revision.lines(ours) },
    { title = "Theirs", lines = revision.lines(theirs) },
  })
end

function M.conflict(picker, item)
  local status = item and item.status or ""
  if not (status:find("U") or status == "AA" or status == "DD") then
    return warn("select a conflicted file")
  end
  revision.read(item.cwd, { "show", ":2:" .. item.file }, function(ours, err)
    if picker.closed then
      return
    end
    if not ours then
      return warn(err)
    end
    local args = { "show", ":3:" .. item.file }
    revision.read(item.cwd, args, function(theirs, problem)
      if picker.closed then
        return
      end
      if not theirs then
        return warn(problem)
      end
      picker:close()
      vim.schedule(function()
        show(item, ours, theirs)
      end)
    end)
  end)
end

function M.hunks(picker)
  picker:close()
  vim.schedule(require("iara.features.git").diff)
end

function M.history(picker)
  picker:close()
  vim.schedule(require("iara.features.git").history)
end

return M
