--- Keep fuzzy filtering local. Only a source change or live text query
--- needs to restart the finder.
local M = {}
local sources = {
  ["@"] = "Symbols",
  ["#"] = "Text",
  [">"] = "Commands",
  [":"] = "Line",
  ["?"] = "Shortcuts",
  ["!"] = "Command history",
}

function M.parse(text)
  local name = sources[text:sub(1, 1)]
  return name or "Files", name and vim.trim(text:sub(2)) or text
end

local function line_item(buf, query)
  local row = tonumber(query)
  if
    not row
    or row % 1 ~= 0
    or row < 1
    or row > vim.api.nvim_buf_line_count(buf)
  then
    return {}
  end
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  return { { buf = buf, pos = { row, 0 }, text = row .. "  " .. line } }
end

-- The generic line finder extracts every highlight before returning.
-- Here only plain text is displayed, so stream small, interruptible batches.
local function buffer_lines(buf, ctx)
  local api = vim.api
  local tick = api.nvim_buf_get_changedtick(buf)
  local count = api.nvim_buf_line_count(buf)
  return function(emit)
    for start = 0, count - 1, 512 do
      local lines = ctx.async:schedule(function()
        if
          api.nvim_buf_is_loaded(buf)
          and api.nvim_buf_get_changedtick(buf) == tick
        then
          return api.nvim_buf_get_lines(buf, start, start + 512, false)
        end
      end)
      if not lines then
        return
      end
      for index, line in ipairs(lines) do
        emit({
          buf = buf,
          text = line,
          pos = { start + index, (line:find("%S") or 1) - 1 },
        })
      end
    end
  end
end

local function symbols(buf, ctx)
  local opts = { filter = { default = true } }
  local method = "textDocument/documentSymbol"
  if #vim.lsp.get_clients({ bufnr = buf, method = method }) > 0 then
    return require("snacks.picker.source.lsp").symbols(opts, ctx)
  end
  local trees = require("snacks.picker.source.treesitter")
  local ok, items = pcall(trees.symbols, opts, ctx)
  if ok and #items > 0 then
    return items
  end
  -- Bundled parsers can ship without a locals query. Offer searchable
  -- buffer lines in that case, including unsaved function declarations.
  ctx.picker.title = "Buffer lines · no symbols available"
  return buffer_lines(buf, ctx)
end

local function find(mode, opts, ctx)
  local source = "snacks.picker.source."
  local buf = ctx.filter.current_buf
  if mode == "Text" then
    if ctx.filter.search == "" then
      return {}
    end
    return require(source .. "grep").grep(opts, ctx)
  elseif mode == "Line" then
    return line_item(buf, ctx.filter.search)
  elseif mode == "Symbols" then
    return symbols(buf, ctx)
  elseif mode == "Shortcuts" then
    return vim.api.nvim_buf_call(buf, function()
      return require(source .. "vim").keymaps({
        modes = { "n", "x", "i", "t" },
        global = true,
        ["local"] = true,
        plugs = false,
      })
    end)
  elseif mode == "Commands" then
    return vim.api.nvim_buf_call(buf, require(source .. "vim").commands)
  elseif mode == "Command history" then
    return require(source .. "vim").history({ name = ":" })
  end
  return require(source .. "files").files(opts, ctx)
end

local function confirm(picker, item)
  if not item then
    return
  end
  if item.cmd then
    picker:close()
    -- Populate the command line for review. Never replay history on Enter.
    vim.schedule(function()
      local text = item.cmd:gsub("[%c]", " ")
      vim.api.nvim_feedkeys(":" .. text, "n", true)
    end)
  elseif item.key then
    vim.notify(item.key .. "  " .. (item.item.desc or item.text))
  else
    picker:action("jump")
  end
end

local function format(item, picker)
  if item.file and not item.key then
    return require("snacks.picker.format").file(item, picker)
  end
  return { { item.text } }
end

function M.open(query)
  local ok, snacks = pcall(require, "snacks")
  if not ok or not snacks.picker then
    return vim.notify("Iara: universal search requires Snacks picker")
  end
  local mode
  local layout = require("iara.features.picker.layout")
  local function transform(picker, filter)
    local next_mode, pattern = M.parse(filter.pattern)
    local changed = next_mode ~= mode
    mode = next_mode
    picker.title = mode
      .. "  ·  @ symbols  # text  > commands  : line  ? keys  ! history"
    local live = mode == "Text" or mode == "Line"
    filter.pattern = live and "" or pattern
    filter.search = live and pattern or ""
    return changed
  end
  return snacks.picker.pick({
    title = "Search",
    focus = "input",
    on_show = function(picker)
      if picker:is_focused() then
        vim.cmd.startinsert({ bang = true })
      end
    end,
    pattern = query or "",
    cwd = vim.fn.getcwd(),
    layout = { layout = layout.layout() },
    show_empty = true,
    filter = { transform = transform },
    regex = false,
    finder = function(opts, ctx)
      return find(mode, opts, ctx)
    end,
    format = format,
    confirm = confirm,
  })
end

return M
