--- Restore a tab from data only. Shell arguments and commands are never saved.
local state = require("iara.core.state")
local api = vim.api
local M = {}

local function leaf(win, counts)
  local buf = api.nvim_win_get_buf(win)
  local name = api.nvim_buf_get_name(buf)
  local node = { active = win == api.nvim_get_current_win() }
  if vim.bo[buf].buftype == "terminal" then
    local registry = package.loaded["iara.features.terminal.registry"]
    local shell = registry and registry.for_buffer(buf)
    if not shell or shell.role == "agent" or shell.status ~= "running" then
      return
    end
    node.directory = require("iara.features.terminal.output").directory(shell)
    node.name = vim.b[buf].iara_name
    counts.shells = counts.shells + 1
  elseif vim.bo[buf].buftype == "" or vim.bo[buf].filetype == "iara-pdf" then
    if vim.fn.filereadable(name) ~= 1 then
      return
    end
    node.file = name
    node.position = api.nvim_win_call(win, vim.fn.winsaveview)
    node.pdf = vim.bo[buf].filetype == "iara-pdf"
    if node.pdf then
      node.reading = require("iara.features.pdf.view").position(win)
    end
    counts.files = counts.files + 1
  else
    return
  end
  return node
end

local function capture(layout, counts)
  local kind, value = unpack(layout)
  if kind == "leaf" then
    local node = leaf(value, counts)
    if node then
      node.width = api.nvim_win_get_width(value)
      node.height = api.nvim_win_get_height(value)
    end
    return node
  end
  local node = { kind = kind, children = {}, width = 0, height = 0 }
  for _, child in ipairs(value) do
    local entry = capture(child, counts)
    if entry then
      table.insert(node.children, entry)
      node.width = kind == "row" and node.width + entry.width
        or math.max(node.width, entry.width)
      node.height = kind == "col" and node.height + entry.height
        or math.max(node.height, entry.height)
    end
  end
  if #node.children > 1 then
    return node
  end
  return node.children[1]
end

local function hidden_files(cwd)
  local files = {}
  for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
    if
      #info.windows == 0
      and vim.bo[info.bufnr].buftype == ""
      and vim.fs.relpath(cwd, info.name)
      and vim.fn.filereadable(info.name) == 1
    then
      table.insert(files, { path = info.name, line = info.lnum })
      if #files >= 100 then
        break
      end
    end
  end
  return files
end

local function restore_hidden(files)
  for _, file in ipairs(files or {}) do
    if vim.fn.filereadable(file.path) == 1 then
      local buf = vim.fn.bufadd(file.path)
      vim.bo[buf].buflisted = true
      if not api.nvim_buf_is_loaded(buf) then
        vim.fn.setpos([['"]], { buf, file.line, 1, 0 })
      end
    end
  end
end

function M.save(silent)
  if silent and vim.t.iara_presentation then
    return
  end
  local cwd = vim.fn.getcwd()
  local data = { files = 0, shells = 0, time = os.time() }
  data.layout = capture(vim.fn.winlayout(), data)
  if not data.layout then
    if not silent then
      vim.notify("Iara: no files or shells to save")
    end
    return
  end
  data.hidden = hidden_files(cwd)
  data.files = data.files + #data.hidden
  local ok, err = state.write("tabs", cwd, data)
  if not ok then
    vim.notify("Iara: " .. err, vim.log.levels.WARN)
  elseif not silent then
    vim.notify("Iara: workspace saved")
  end
  return ok
end

local function open_leaf(node, win, result)
  if node.directory then
    local terminal = package.loaded["iara.features.terminal"]
    if terminal and vim.fn.isdirectory(node.directory) == 1 then
      terminal.restore_split(win, node.directory, node.name)
    else
      table.insert(result.missing, node.directory)
    end
  elseif vim.fn.filereadable(node.file) == 1 then
    local magic = { file = false, bar = false }
    vim.cmd.edit({ args = { node.file }, magic = magic })
    if node.reading then
      require("iara.features.pdf.view").resume(win, node.reading)
    elseif not node.pdf then
      vim.fn.winrestview(node.position)
    end
  else
    table.insert(result.missing, node.file)
  end
  if node.active then
    result.focus = win
  end
end

local function restore(node, win, result)
  api.nvim_set_current_win(win)
  if not node.children then
    return open_leaf(node, win, result)
  end
  local vertical = node.kind == "row"
  local dimension = vertical and "width" or "height"
  local size = vertical and api.nvim_win_get_width or api.nvim_win_get_height
  local resize = vertical and api.nvim_win_set_width or api.nvim_win_set_height
  local available = size(win) - #node.children + 1
  local windows = { win }
  for index = 2, #node.children do
    vim.cmd(vertical and "rightbelow vnew" or "rightbelow new")
    windows[index] = api.nvim_get_current_win()
  end
  for index, child in ipairs(node.children) do
    if index < #windows then
      local share = available * child[dimension] / node[dimension]
      resize(windows[index], math.max(1, math.floor(share + 0.5)))
    end
    restore(child, windows[index], result)
  end
end

function M.resume()
  local cwd = vim.fn.getcwd()
  local data = state.read("tabs", cwd)
  if not data or not data.layout then
    return vim.notify("Iara: no saved workspace here")
  end
  local result = { missing = {} }
  vim.cmd.tabnew()
  vim.cmd.tcd({ args = { cwd }, magic = { file = false, bar = false } })
  local equal = vim.o.equalalways
  vim.o.equalalways = false
  local ok, err =
    pcall(restore, data.layout, api.nvim_get_current_win(), result)
  vim.o.equalalways = equal
  if not ok then
    return vim.notify("Iara: restore interrupted: " .. err, vim.log.levels.WARN)
  end
  restore_hidden(data.hidden)
  if result.focus then
    api.nvim_set_current_win(result.focus)
  end
  if #result.missing > 0 then
    vim.notify(
      "Iara: unavailable paths\n" .. table.concat(result.missing, "\n")
    )
  end
end

return M
