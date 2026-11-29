--- Streaming history records with full object IDs and historical paths.
local M = {}
local patch = require("iara.features.git_patch")

local function record(text, cwd)
  local commit, short, msg, date, author, diff =
    text:match("^(%x+)\n(%x+)\n([^\n]*)\n([^\n]*)\n([^\n]*)\n?(.*)$")
  if not commit then
    return
  end
  return {
    commit = commit,
    short = short,
    text = table.concat({ commit, short, msg, author }, " "),
    msg = msg,
    date = date,
    author = author,
    cwd = cwd,
    diff = diff,
  }
end

local function log_process(cwd, ctx, options)
  local args = {
    "--no-pager",
    "--literal-pathspecs",
    "-c",
    "core.quotepath=false",
    "log",
    "--no-show-signature",
    "--no-notes",
    "--format=%x00%H%n%h%n%s%n%ch%n%an",
  }
  vim.list_extend(args, patch.args)
  vim.list_extend(args, options)
  return require("snacks.picker.source.proc").proc(
    ctx:opts({ cmd = "git", cwd = cwd, args = args, sep = "\0" }),
    ctx
  )
end

function M.find(cwd, ctx, options)
  local process = log_process(cwd, ctx, options)
  return function(emit)
    process(function(raw)
      local item = record(raw.text, cwd)
      if item then
        emit(item)
      end
    end)
  end
end

-- With --name-status -z, path tokens are literal. Consume the expected
-- paths before interpreting a token as a status or a new commit header.
local function consume_path(state, path)
  state.paths = state.paths - 1
  if state.paths == 1 then
    state.old_path = path
    return
  end
  if path == state.path then
    state.item.deleted = state.status == "D"
    state.item.previous_path = state.old_path
    state.path = state.old_path or path
  end
  state.old_path = nil
end

local function accept_file_record(state, cwd, text, emit)
  if state.paths > 0 then
    return consume_path(state, text)
  end
  if text == "" then
    return
  end
  local item = record(text, cwd)
  if item then
    if state.item then
      emit(state.item)
    end
    item.path = state.path
    state.item = item
  elseif state.item then
    state.status = text:gsub("^\n+", "")
    state.paths = state.status:match("^[RC]") and 2 or 1
  end
end

function M.file(cwd, ctx, path)
  local process = log_process(cwd, ctx, {
    "--follow",
    "--find-renames",
    "--name-status",
    "-z",
    "--",
    path,
  })
  return function(emit)
    local state = { path = path, paths = 0 }
    process(function(raw)
      accept_file_record(state, cwd, raw.text, emit)
    end)
    if state.item then
      emit(state.item)
    end
  end
end

function M.line(cwd, ctx, range)
  local find = M.find(cwd, ctx, { "-L", range, "HEAD" })
  return function(emit)
    find(function(item)
      local diff = require("snacks.picker.source.diff").parse(
        vim.split(item.diff, "\n", { plain = true })
      )
      local block = diff.blocks[1]
      if block then
        local left, right = patch.paths(block)
        item.path = right or left or block.file
      end
      item.patch = diff
      emit(item)
    end)
  end
end

function M.format(item, picker)
  local row = vim.tbl_extend("force", item, { commit = item.short })
  return require("snacks.picker.format").git_log(row, picker)
end

local function patch_args(item)
  local args = { "show", "--format=medium", "--diff-merges=first-parent" }
  vim.list_extend(args, patch.args)
  vim.list_extend(args, { "--find-renames", item.commit, "--" })
  if item.path then
    args[#args + 1] = item.path
  end
  if item.previous_path then
    args[#args + 1] = item.previous_path
  end
  return args
end

function M.preview(ctx)
  local item = ctx.item
  patch.preview(
    ctx,
    item.path or item.short,
    not item.patch and patch_args(item)
  )
end

function M.open_patch(picker, item)
  if not item then
    return
  end
  local revision = require("iara.features.git_revision")
  local title = item.short .. " · " .. (item.path or item.msg)
  local function open(diff, err)
    if picker.closed or picker:current({ resolve = false }) ~= item then
      return
    end
    if not diff then
      return vim.notify("Git: " .. err, vim.log.levels.WARN)
    end
    picker:close()
    revision.open_patch(diff, title)
  end
  picker:norm(function()
    if item.patch then
      open(item.patch)
    else
      revision.read(item.cwd, patch_args(item), open)
    end
  end)
end

return M
