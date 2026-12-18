--- Search entry points: open a search and resume the last one.
---
--- The root and scope are snapshotted before any UI opens, so focusing
--- the picker cannot change them. One search is live at a time:
--- opening another closes the previous session. Presentation belongs to
--- `iara.features.search.ui` (task S6), which receives the session.
--- See contracts.md, section 9.1.
local root = require("iara.core.root")
local session_module = require("iara.features.search.session")

local M = {}

local UI_MODULE = "iara.features.search.ui"

-- Keep only the controls needed to resume. A closed session can hold
-- thousands of records and match groups in its last snapshot.
local active, last
local leave_registered = false

local function remember()
  if active then
    require("iara.features.search.query_history").save(last.cwd, last.request)
  end
end

local function finish()
  if active then
    active:close()
  end
end

function M.history()
  remember()
  require("iara.features.search.query_history").open()
end

local function close_on_leave()
  if leave_registered then
    return
  end
  leave_registered = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("IaraSearch", { clear = true }),
    callback = finish,
  })
end

local function present(session)
  local ok, ui = pcall(require, UI_MODULE)
  if not ok or type(ui) ~= "table" or type(ui.open) ~= "function" then
    local detail = ok and "no open function" or tostring(ui)
    vim.notify(
      "Iara: search UI is unavailable: " .. detail,
      vim.log.levels.WARN
    )
    return session:close()
  end
  ui.open(session)
end

local function start(request, search_root, cwd)
  finish()
  local session = session_module.new(request, search_root, true)
  active = session
  last = {
    request = session.request,
    root = session.root,
    cwd = cwd or vim.fn.getcwd(),
  }
  session.on_close = function()
    remember()
    active = nil
  end
  close_on_leave()
  present(session)
  return session
end

local function start_in_directory(request, directory)
  local project, path = root.from_directory(directory)
  if
    not request.scope
    and path ~= project.path
    and root.relative_path(project.path, path)
  then
    request = vim.tbl_extend("force", request, {
      scope = { kind = "directory", path = path },
    })
  end
  return start(request, project)
end

---Open a search for the invoking buffer's root or the given directory.
---When a directory belongs to a larger project, it is the initial scope.
---Without `mode`, both lanes run (the combined search of the session API).
---@param opts IaraSearchRequest?
---@param directory string? Window working directory for Find files.
---@return table session The new search session (see session.new).
function M.open(opts, directory)
  if directory then
    return start_in_directory(opts or {}, directory)
  end
  return start(opts or {}, root.resolve(0))
end

---Restore the previous request controls and root, then rerun in a new
---session (results are never reused). Notifies when there is nothing to
---resume.
---@return table|nil session
function M.resume()
  if not last then
    return require("iara.features.search.query_history").open(true)
  end
  return start(last.request, last.root, last.cwd)
end

return M
