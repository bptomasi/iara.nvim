--- Search the committed contents of local and remote-tracking branches.
local M = {}
local revision = require("iara.features.git_revision")

local function group_refs(text)
  local trees, names = {}, {}
  for line in vim.gsplit(text, "\n", { plain = true, trimempty = true }) do
    local tree, name = line:match("^(%x+)\trefs/[^/]+/(.-)\t$")
    if tree and name then
      if not names[tree] then
        trees[#trees + 1] = tree
        names[tree] = {}
      end
      table.insert(names[tree], name)
    end
  end
  local labels = vim.tbl_map(function(branches)
    return table.concat(branches, " · ")
  end, names)
  return { trees = trees, labels = labels }
end

function M.refs(cwd, ready)
  revision.read(cwd, {
    "for-each-ref",
    "--format=%(tree)%09%(refname)%09%(symref)",
    "refs/heads",
    "refs/remotes",
  }, function(text, err)
    if not text then
      return ready(nil, err)
    end
    ready(group_refs(text))
  end)
end

local function result(cwd, label, tree, file, pos, code, length)
  return {
    cwd = cwd,
    tree = tree,
    file = file,
    branches = label,
    line = code:gsub("\r$", ""),
    pos = pos,
    end_pos = { pos[1], pos[2] + length },
    text = label .. " " .. file .. " " .. code,
  }
end

-- Field delimiters are NUL, and only the source text ends with LF.
local function consume(buffer, cwd, refs, length, emit)
  local pos = 1
  while true do
    local tree, file, line, col, code, next_pos =
      buffer:match("^(%x+):([^%z]+)%z(%d+)%z(%d+)%z([^\n]*)\n()", pos)
    if not next_pos then
      return buffer:sub(pos)
    end
    local location = { tonumber(line), tonumber(col) - 1 }
    emit(result(cwd, refs.labels[tree], tree, file, location, code, length))
    pos = next_pos
  end
end

function M.find(cwd, refs, ctx)
  local query = ctx.filter.search
  if query == "" or #refs.trees == 0 then
    return {}
  end
  local args = {
    "grep",
    "-z",
    "-n",
    "--column",
    "-I",
    "-F",
    "--no-color",
    "-e",
    query,
  }
  vim.list_extend(args, refs.trees)
  args[#args + 1] = "--"
  local proc = require("snacks.picker.source.proc").proc(
    ctx:opts({
      cmd = "git",
      cwd = cwd,
      args = args,
      raw = true,
      notify = false, -- Git exits with status 1 for a query without matches.
    }),
    ctx
  )
  return function(emit)
    local pending = ""
    proc(function(chunk)
      pending = consume(pending .. chunk.text, cwd, refs, #query, emit)
    end)
  end
end

function M.format(item, picker)
  local align = require("snacks.picker.util").align
  local label = align(item.branches, 22, { truncate = true })
  local chunks = { { label, "Special" }, { "  " } }
  vim.list_extend(
    chunks,
    require("snacks.picker.format").filename(item, picker)
  )
  local begin, finish = item.pos[2], item.end_pos[2]
  chunks[#chunks + 1] = { item.line:sub(1, begin), "Comment" }
  chunks[#chunks + 1] = {
    item.line:sub(begin + 1, finish),
    "SnacksPickerMatch",
  }
  chunks[#chunks + 1] = { item.line:sub(finish + 1), "Comment" }
  return chunks
end

local function file_args(item)
  return { "show", item.tree .. ":" .. item.file }
end

local function title(item)
  return item.branches .. " · " .. item.file
end

function M.preview(ctx)
  ctx.preview:set_title(title(ctx.item))
  revision.preview_read(ctx, file_args(ctx.item), function(text)
    ctx.preview:set_lines(revision.lines(text))
    ctx.preview:highlight({ file = ctx.item.file, buf = ctx.buf })
    ctx.preview:loc()
  end)
end

function M.open(picker, item)
  if not item then
    return
  end
  picker:norm(function()
    revision.read(item.cwd, file_args(item), function(text, err)
      if picker.closed or picker:current({ resolve = false }) ~= item then
        return
      end
      if not text then
        return vim.notify("Git: " .. err, vim.log.levels.WARN)
      end
      picker:close()
      revision.open_snapshot(text, title(item), item.file, item.pos)
    end)
  end)
end

return M
