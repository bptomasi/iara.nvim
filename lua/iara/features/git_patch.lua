--- Git patches with line numbers and foreground-only change colors.
local M = {}
local api = vim.api
local colors = api.nvim_create_namespace("iara.git.colors")
local marks = api.nvim_create_namespace("iara.git.patch")

M.args = {
  "--no-color",
  "--no-ext-diff",
  "--no-textconv",
  "--src-prefix=a/",
  "--dst-prefix=b/",
}

local row_colors = {
  SnacksDiffAdd = "Added",
  SnacksDiffDelete = "Removed",
  SnacksDiffContext = "Normal",
  SnacksDiffConflict = "WarningMsg",
}

local groups = {
  SnacksPickerPreview = "Normal",
  NormalFloat = "Normal",
  SnacksDiffHeader = "Title",
  SnacksDiffAddLineNr = "Added",
  SnacksDiffDeleteLineNr = "Removed",
  SnacksDiffContextLineNr = "LineNr",
  SnacksDiffConflictLineNr = "WarningMsg",
  DiffAdd = "Added",
  DiffDelete = "Removed",
  DiffChange = "Normal",
  DiffText = "Removed",
  DiffTextAdd = "Added",
}

for group, link in pairs(vim.tbl_extend("force", groups, row_colors)) do
  api.nvim_set_hl(colors, group, { link = link })
end

function M.use_colors(win)
  local previous = api.nvim_get_hl_ns({ winid = win })
  api.nvim_win_set_hl_ns(win, colors)
  return math.max(0, previous)
end

function M.render(buf, patch)
  local diff = require("snacks.picker.util.diff")
  local rows = diff.format(patch)
  for _, row in ipairs(rows) do
    for _, chunk in ipairs(row) do
      local hls = chunk[2]
      if type(hls) == "table" and row_colors[hls[1]] then
        chunk[2] = hls[1]
      end
    end
  end
  require("snacks.picker.util.highlight").render(buf, marks, rows)
end

local function paint(ctx, buf, patch)
  if type(patch) == "string" and vim.trim(patch) == "" then
    return ctx.preview:notify("No patch to show", "info")
  end
  M.render(buf, patch)
  ctx.preview:wo(ctx.picker.opts.previewers.diff.wo or {})
end

function M.preview(ctx, title, args)
  ctx.preview:set_title(title)
  if not args then
    local buf = ctx.preview:scratch()
    M.use_colors(ctx.win)
    return paint(ctx, buf, ctx.item.patch or ctx.item.diff)
  end
  require("iara.features.git_revision").preview_read(
    ctx,
    args,
    function(text, buf)
      paint(ctx, buf, text)
    end
  )
  M.use_colors(ctx.win)
end

local escaped = {
  a = "\a",
  b = "\b",
  t = "\t",
  n = "\n",
  v = "\v",
  f = "\f",
  r = "\r",
}

local function unquote(path)
  local value = path:match('^"(.*)"$')
  if not value then
    return path
  end
  local parts, cursor = {}, 1
  while cursor <= #value do
    local slash = value:find("\\", cursor, true)
    if not slash then
      parts[#parts + 1] = value:sub(cursor)
      break
    end
    parts[#parts + 1] = value:sub(cursor, slash - 1)
    local octal = value:sub(slash + 1, slash + 3)
    if octal:match("^[0-7][0-7][0-7]$") then
      parts[#parts + 1] = string.char(tonumber(octal, 8))
      cursor = slash + 4
    else
      local char = value:sub(slash + 1, slash + 1)
      parts[#parts + 1] = escaped[char] or char
      cursor = slash + 2
    end
  end
  return table.concat(parts)
end

function M.paths(block)
  local left, right = block.left, block.right
  for _, line in ipairs(block.header) do
    if vim.startswith(line, "--- ") then
      left = unquote(line:sub(5):gsub("\t.*$", "")):gsub("^a/", "")
    elseif vim.startswith(line, "+++ ") then
      right = unquote(line:sub(5):gsub("\t.*$", "")):gsub("^b/", "")
    elseif vim.startswith(line, "rename from ") then
      left = unquote(line:sub(13))
    elseif vim.startswith(line, "rename to ") then
      right = unquote(line:sub(11))
    end
  end
  return left ~= "/dev/null" and left or nil,
    right ~= "/dev/null" and right or nil
end

return M
