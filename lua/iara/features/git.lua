--- Git worktree, history, and comparison pickers.
local M = {}
local api = vim.api
local patch = require("iara.features.git_patch")
local history = require("iara.features.git_log")
local revision = require("iara.features.git_revision")

local function notice(message)
  vim.notify("Git: " .. message, vim.log.levels.INFO)
end

local function repository()
  local project = require("iara.core.root").resolve(0)
  local cwd = vim.fs.root(project.path, ".git")
  if not cwd then
    notice("no Git worktree for this project")
  end
  return cwd
end

local function source_file()
  local buf = api.nvim_get_current_buf()
  local path = api.nvim_buf_get_name(buf)
  local cwd = path ~= ""
    and vim.bo[buf].buftype == ""
    and vim.fs.root(path, ".git")
  if not cwd then
    notice("open a file in a Git worktree first")
    return
  end
  return {
    cwd = cwd,
    buf = buf,
    path = path,
    relative = vim.fs.relpath(cwd, path),
    filetype = vim.bo[buf].filetype,
  }
end

local function picker_keys(modal)
  local input = modal.keys("input")
  input["<Tab>"] = { "select_and_next", mode = { "n", "i" } }
  input["<c-r>"] = false
  return input
end

local function browse(source, options, hints)
  local ok, snacks = pcall(require, "snacks")
  if not ok or not snacks.picker then
    notice("the Git picker is unavailable")
    return
  end
  local modal = require("iara.features.picker.modal")
  local layout = require("iara.features.picker.layout")
  layout.define_highlights()
  modal.define_highlights()
  local state = modal.new()
  local opts = vim.tbl_deep_extend("force", {
    prompt = " ❯ ",
    focus = "list",
    layout = { layout = layout.layout() },
    actions = state:actions(),
    win = {
      input = { keys = picker_keys(modal) },
      list = { keys = modal.keys("list"), wo = layout.list_wo() },
    },
    on_show = function(picker)
      state:attach(picker)
      state:decorate(picker, {
        insert = vim.list_extend({ { "⏎", "open" } }, hints or {}),
        normal = modal.normal_hints(hints),
      })
    end,
  }, options)
  return snacks.picker.pick(source, opts)
end

local FILTERS = {
  { key = "a", name = "All", pattern = "." },
  { key = "s", name = "Staged", pattern = "^[MADRCT]" },
  { key = "u", name = "Unstaged", pattern = "^.[MADRCTU]" },
  { key = "n", name = "New", pattern = "^%?%?$" },
}

local function conflicted(status)
  return status:find("U") ~= nil or status == "AA" or status == "DD"
end

local function find_status(cwd, ctx)
  local args = { "status", "--porcelain=v1", "-z", "--untracked-files=all" }
  local proc = require("snacks.picker.source.proc")
  local options = { cmd = "git", cwd = cwd, args = args, sep = "\0" }
  local find = proc.proc(options, ctx)
  return function(emit)
    local rename
    find(function(raw)
      if rename then
        rename.rename = raw.text
        emit(rename)
        rename = nil
        return
      end
      local status, file = raw.text:match("^(..) (.+)$")
      if status then
        local item = { status = status, file = file, cwd = cwd, text = file }
        if status:find("[RC]") then
          rename = item
        else
          emit(item)
        end
      end
    end)
  end
end

local function status_diff(item, filter)
  local args = vim.list_extend({ "diff", "--patch" }, patch.args)
  local column = 2
  if conflicted(item.status) then
    args[#args + 1] = "--cc"
  elseif filter ~= "u" and item.status:sub(1, 1) ~= " " then
    args[#args + 1] = "--cached"
    column = 1
  end
  vim.list_extend(args, { "--find-renames", "--", item.file })
  if item.rename and item.status:sub(column, column):find("[RC]") then
    args[#args + 1] = item.rename
  end
  return args
end

local function preview_status(ctx, filter)
  local item = ctx.item
  if item.status == "??" then
    return require("snacks.picker.preview").file(ctx)
  end
  patch.preview(ctx, vim.fs.basename(item.file), status_diff(item, filter))
end

local function open_status(picker, current, filter)
  local item = picker.list.selected[1] or current
  if not item then
    return
  end
  if vim.uv.fs_lstat(vim.fs.joinpath(item.cwd, item.file)) then
    return picker:action("jump")
  end
  if item.status == "??" then
    return notice("this untracked file no longer exists")
  end
  revision.read(item.cwd, status_diff(item, filter), function(diff, err)
    if picker.closed then
      return
    end
    if not diff or diff == "" then
      return notice(err or "this file no longer exists")
    end
    picker:close()
    revision.open_patch(diff, vim.fs.basename(item.file))
  end)
end

local function bind_review(opts)
  local review = require("iara.features.git_review")
  for key, action in pairs({ D = "hunks", H = "history", C = "conflict" }) do
    opts.actions[action] = review[action]
    opts.win.list.keys[key] = action
    opts.win.input.keys[key] = { action, mode = "n" }
  end
  return { { "D", "diff" }, { "H", "history" }, { "C", "conflict" } }
end

local function status_picker(cwd)
  local filter = FILTERS[1]
  local opts = {
    cwd = cwd,
    title = "Git changes",
    show_empty = true,
    finder = function(_, ctx)
      return find_status(cwd, ctx)
    end,
    actions = {},
    win = { input = { keys = {} }, list = { keys = {} } },
    transform = function(item)
      if conflicted(item.status) then
        return filter.key == "a" or filter.key == "u"
      end
      return item.status:find(filter.pattern) ~= nil
    end,
    preview = function(ctx)
      preview_status(ctx, filter.key)
    end,
    confirm = function(picker, item)
      open_status(picker, item, filter.key)
    end,
  }
  local hints = bind_review(opts)
  for _, choice in ipairs(FILTERS) do
    local action = "git_filter_" .. choice.key
    local key = "<a-" .. choice.key .. ">"
    opts.win.input.keys[key] = { action, mode = { "i", "n" } }
    opts.win.list.keys[key] = action
    hints[#hints + 1] = { "A-" .. choice.key, choice.name:lower() }
    opts.actions[action] = function(picker)
      filter = choice
      picker.title = choice.key == "a" and "Git changes"
        or ("Git changes · " .. choice.name)
      picker:find()
    end
  end
  return browse("git_status", opts, hints)
end

function M.status()
  local cwd = repository()
  if cwd then
    return status_picker(cwd)
  end
end

local function open_patch(picker, item)
  if item and item.diff then
    local title = item.file and vim.fs.basename(item.file) or "Patch"
    picker:close()
    revision.open_patch(item.diff, title)
  end
end

local function locate_hunk(item)
  if not item.pos then
    return
  end
  local left, right = patch.paths(item.block)
  item.file = right or left or item.file
  if item.block.rename then
    item.rename = left
  end
  local markers, body = item.diff:match("\n(@@+)[^\n]*\n(.*)")
  if body then
    local line = item.pos[1]
    local context = (" "):rep(#markers - 1)
    for row in vim.gsplit(body, "\n", { plain = true }) do
      if not vim.startswith(row, context) then
        break
      end
      line = line + 1
    end
    item.pos[1] = math.max(1, line)
  end
  item.text = item.file .. ":" .. item.pos[1]
end

local function preview_patch(ctx)
  patch.preview(ctx, vim.fs.basename(ctx.item.file))
end

local function patch_finder(cwd, args, grouped, ctx)
  return require("snacks.picker.source.diff").diff(
    ctx:opts({
      cmd = "git",
      args = args,
      cwd = cwd,
      group = grouped,
    }),
    ctx
  )
end

local function diff_args(...)
  local args = { "--no-pager", "-c", "core.quotepath=false", "diff", "--patch" }
  vim.list_extend(args, patch.args)
  return vim.list_extend(args, { ... })
end

local function worktree_hunks(cwd, ctx)
  local worktree = patch_finder(cwd, diff_args("--cc"), false, ctx)
  local staged =
    patch_finder(cwd, diff_args("--cached", "--diff-filter=u"), false, ctx)
  return function(emit)
    worktree(emit)
    staged(function(item)
      item.staged = true
      emit(item)
    end)
  end
end

local function chosen_hunk(picker, current)
  return picker.list.selected[1] or current
end

local function jump_hunk(picker, item, buf, baseline)
  if picker.closed or vim.startswith(api.nvim_get_mode().mode, "i") then
    return
  end
  item.buf = buf
  item.pos[1] = revision.buffer_line(buf, baseline, item.pos[1])
  picker:action("jump")
end

local function open_hunk(picker, current, base)
  local item = chosen_hunk(picker, current)
  if not item then
    return
  end
  local path = vim.fs.joinpath(item.cwd, item.file)
  local stat = vim.uv.fs_lstat(path)
  if item.block.delete or not stat or stat.type ~= "file" then
    return open_patch(picker, item)
  end
  local buf = vim.fn.bufadd(path)
  vim.fn.bufload(buf)
  if vim.bo[buf].autoread and not vim.bo[buf].modified then
    vim.cmd("checktime " .. buf)
  end
  local baseline = item.staged and ":" or base
  if baseline then
    revision.read(item.cwd, { "show", baseline .. item.file }, function(text)
      if
        not picker.closed
        and api.nvim_buf_is_loaded(buf)
        and chosen_hunk(picker, picker:current({ resolve = false })) == item
      then
        jump_hunk(picker, item, buf, text)
      end
    end)
  else
    local disk = vim.bo[buf].modified and revision.disk_text(path) or nil
    jump_hunk(picker, item, buf, disk)
  end
end

function M.diff()
  local cwd = repository()
  if cwd then
    return browse("git_diff", {
      cwd = cwd,
      title = "Git diffs",
      actions = { iara_stage = require("iara.features.git_review").stage },
      win = {
        list = { keys = { S = "iara_stage" } },
        input = { keys = { S = { "iara_stage", mode = "n" } } },
      },
      finder = function(_, ctx)
        return worktree_hunks(cwd, ctx)
      end,
      jump = { match = false },
      transform = locate_hunk,
      preview = preview_patch,
      confirm = function(picker, item)
        picker:norm(function()
          open_hunk(picker, item)
        end)
      end,
    }, { { "S", "stage/unstage" } })
  end
end

local function commit_files(picker, item)
  if not item then
    return
  end
  local args = {
    "--no-pager",
    "-c",
    "core.quotepath=false",
    "show",
    "--format=",
    "--diff-merges=first-parent",
  }
  vim.list_extend(args, patch.args)
  vim.list_extend(args, {
    "--find-renames",
    item.commit,
    "--",
  })
  picker:close()
  vim.schedule(function()
    browse("iara_git_commit", {
      title = item.short .. " · " .. item.msg,
      cwd = item.cwd,
      show_empty = true,
      finder = function(_, ctx)
        return patch_finder(item.cwd, args, true, ctx)
      end,
      format = "git_status",
      transform = locate_hunk,
      preview = preview_patch,
      confirm = open_patch,
    })
  end)
end

local function history_picker(source, opts, hints)
  opts.format = history.format
  opts.preview = history.preview
  opts.supports_live = opts.live == true
  opts.confirm = history.open_patch
  return browse(source, opts, hints)
end

local function commit_history(opts)
  local keys = { ["<a-f>"] = { "git_commit_files", mode = { "i", "n" } } }
  opts.actions = { git_commit_files = commit_files }
  opts.win = { input = { keys = keys }, list = { keys = keys } }
  return history_picker("git_log", opts, { { "A-f", "files" } })
end

function M.history()
  local cwd = repository()
  if cwd then
    return commit_history({
      cwd = cwd,
      title = "Git history",
      finder = function(_, ctx)
        return history.find(cwd, ctx, { "--no-patch" })
      end,
    })
  end
end

local function compare_revision(source, picker, item)
  if item then
    if item.deleted then
      return notice(
        "this commit deleted the file. Press Enter to open its patch"
      )
    end
    picker:close()
    revision.compare_file(source, item)
  end
end

local function file_log(source, range)
  local compare = "git_compare_revision"
  local keys = { d = compare, ["<a-d>"] = { compare, mode = { "i", "n" } } }
  local opts = {
    title = range and "Git line history" or "Git file history",
    cwd = source.cwd,
    finder = function(_, ctx)
      if range then
        return history.line(source.cwd, ctx, range)
      end
      return history.file(source.cwd, ctx, source.relative)
    end,
    actions = {
      git_compare_revision = function(picker, item)
        compare_revision(source, picker, item)
      end,
    },
    win = {
      input = { keys = keys },
      list = { keys = keys },
    },
  }
  local name = range and "git_log_line" or "git_log_file"
  return history_picker(name, opts, { { "A-d", "compare" } })
end

function M.file_history()
  local source = source_file()
  if source then
    return file_log(source)
  end
end

function M.line_history()
  local source = source_file()
  if not source then
    return
  end
  local win = api.nvim_get_current_win()
  local line = api.nvim_win_get_cursor(win)[1]
  local anchor = line
  if api.nvim_get_mode().mode:match("^[vV\22]") then
    anchor = vim.fn.line("v")
    api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
  end
  local first, last = math.min(line, anchor), math.max(line, anchor)
  revision.committed_range(source, first, last, function(start, finish)
    if
      api.nvim_get_current_win() == win
      and api.nvim_get_current_buf() == source.buf
    then
      file_log(source, ("%d,%d:%s"):format(start, finish, source.relative))
    end
  end)
end

local function compare_ref(picker, item)
  if not item then
    return
  end
  local args = diff_args(item.ref .. "...HEAD", "--")
  picker:close()
  vim.schedule(function()
    browse("iara_git_comparison", {
      cwd = item.cwd,
      title = "Changes since " .. item.text,
      show_empty = true,
      finder = function(_, ctx)
        return patch_finder(item.cwd, args, false, ctx)
      end,
      format = "git_status",
      jump = { match = false },
      transform = locate_hunk,
      preview = preview_patch,
      confirm = function(comparison, current)
        comparison:norm(function()
          open_hunk(comparison, current, "HEAD:")
        end)
      end,
    })
  end)
end

local function ref_item(item, cwd)
  local ref, hash = item.text:match("^(.-)\t(%x+)$")
  if not ref then
    return false
  end
  item.ref = ref
  item.commit = ref
  item.cwd = cwd
  item.hash = hash
  local prefix = ref:match("^refs/([^/]+)/")
  item.kind = prefix == "heads" and "branch"
    or (prefix == "tags" and "tag" or "remote")
  item.text = ref:gsub("^refs/[^/]+/", "")
end

local function find_refs(cwd, ctx)
  return require("snacks.picker.source.proc").proc(
    ctx:opts({
      cmd = "git",
      cwd = cwd,
      args = {
        "for-each-ref",
        "--sort=-committerdate",
        "--format=%(refname)%09%(objectname:short)",
        "refs/heads",
        "refs/remotes",
        "refs/tags",
      },
      transform = function(item)
        return ref_item(item, cwd)
      end,
    }),
    ctx
  )
end

function M.compare()
  local cwd = repository()
  if not cwd then
    return
  end
  return browse("iara_git_refs", {
    cwd = cwd,
    title = "Compare with branch or tag",
    finder = function(_, ctx)
      return find_refs(cwd, ctx)
    end,
    format = function(item)
      return {
        { ("%-7s"):format(item.kind), "Special" },
        { item.text, "NormalFloat" },
        { "  " .. item.hash, "Comment" },
      }
    end,
    preview = "git_log",
    confirm = compare_ref,
  })
end

local function search_patches(cwd, ctx)
  local query = ctx.filter.search
  if query == "" then
    return {}
  end
  -- Git -G uses extended regular expressions. Treat the prompt as text.
  local literal = query:gsub("([\\.^$%*+?(){}%[%]|])", "\\%1")
  return history.find(cwd, ctx, { "--no-patch", "-G" .. literal })
end

function M.search()
  local cwd = repository()
  if cwd then
    return commit_history({
      cwd = cwd,
      title = "Search Git patches",
      live = true,
      show_empty = true,
      finder = function(_, ctx)
        return search_patches(cwd, ctx)
      end,
    })
  end
end

function M.branch_search(query)
  local cwd = repository()
  if not cwd then
    return
  end
  local branches = require("iara.features.git_branches")
  branches.refs(cwd, function(refs, err)
    if not refs then
      return vim.notify("Git: " .. err, vim.log.levels.WARN)
    end
    if #refs.trees == 0 then
      return notice("no branches to search")
    end
    browse("iara_git_branches", {
      cwd = cwd,
      title = "Search Git branches",
      search = query,
      live = true,
      show_empty = true,
      finder = function(_, ctx)
        return branches.find(cwd, refs, ctx)
      end,
      format = branches.format,
      preview = branches.preview,
      confirm = branches.open,
    })
  end)
end

return M
