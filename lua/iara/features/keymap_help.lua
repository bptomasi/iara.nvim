--- Search editor and picker shortcuts and open Neovim's command index.
local M = {}
local categories = require("iara.features.keymap_categories")
local descriptions = require("iara.features.keymap_descriptions")
local neovim = require("iara.features.keymap_neovim")
local search_shortcuts = require("iara.features.search.shortcuts")
local MAP_MODES = { "n", "x", "s", "o", "i", "c", "t", "l" }
local CATEGORY_KEY = "<c-g>"
local CATEGORY_WIDTH = #"Diagnostics"

local MODES = {
  [" "] = "Normal / Visual / Operator",
  ["!"] = "Insert / Command-line",
  n = "Normal",
  v = "Visual / Select",
  x = "Visual",
  s = "Select",
  o = "Operator-pending",
  i = "Insert",
  c = "Command-line",
  t = "Terminal",
  l = "Language mapping",
}

local KEYS = { Space = "Space ", CR = "Enter", BS = "Backspace", lt = "<" }
local MODIFIERS = { C = "Ctrl+", M = "Alt+", S = "Shift+", D = "Super+" }

local HINTS = {
  insert = {
    { "Ctrl+G", "categories" },
    { "⏎", "details" },
    { "F1", "Vim commands" },
    { "Esc", "normal" },
  },
  normal = {
    { "j/k", "move" },
    { "Ctrl+G", "categories" },
    { "⏎", "details" },
    { "F1", "Vim commands" },
    { "i", "search" },
    { "q", "close" },
  },
}

local PREVIEW_WINDOW = {
  keys = { ["<F1>"] = "vim_commands", [CATEGORY_KEY] = "choose_category" },
  wo = {
    wrap = true,
    linebreak = true,
    number = false,
    relativenumber = false,
  },
}

local function key_label(raw)
  return (
    vim.fn.keytrans(raw):gsub("<([^<>]+)>", function(key)
      return KEYS[key] or (key:gsub("([CMSD])%-", MODIFIERS))
    end)
  )
end

local function detail(item, map, explanation)
  local scope = map.scope or (map.buffer > 0 and "Current buffer" or "Global")
  local icon = categories.style(item.category)
  local rows = { item.description, "" }
  if explanation then
    vim.list_extend(rows, { explanation, "" })
  end
  vim.list_extend(rows, {
    "Keys    " .. item.keys,
    "Mode    " .. (map.scope and "Normal / Insert" or item.mode_name),
    "Group   " .. icon .. " " .. item.category,
    "Scope   " .. scope,
  })
  if map.rhs and map.rhs ~= "" then
    rows[#rows + 1] = ""
    rows[#rows + 1] = "Mapping " .. vim.fn.strtrans(map.rhs)
  elseif map.desc and map.desc ~= item.description then
    rows[#rows + 1] = ""
    rows[#rows + 1] = "Action  " .. vim.fn.strtrans(map.desc)
  elseif item.file and item.pos and item.pos[1] > 0 then
    rows[#rows + 1] = ""
    rows[#rows + 1] = "Defined in"
    rows[#rows + 1] = vim.fn.fnamemodify(item.file, ":~:.")
      .. ":"
      .. item.pos[1]
  end
  return table.concat(rows, "\n")
end

local function describe(map)
  if map.scope then
    return map.desc, map.detail
  end
  local desc = map.desc
  if desc and desc ~= "" then
    local label, explanation = neovim.get(desc)
    return vim.fn.strtrans(label or desc),
      explanation or descriptions.get(desc, map.mode)
  end
  if map.rhs and map.rhs ~= "" then
    return "Run mapped keys", "Executes the command or keys shown below."
  end
  return "Run Lua callback", "Calls a Lua function registered for this key."
end

local function add_details(item)
  local map = item.item
  if map.desc == "which-key" then
    return false
  end
  local raw = map.lhsraw or vim.keycode(map.lhs)
  local label, explanation = describe(map)
  item.keys = key_label(raw)
  item.mode_name = map.scope and "Picker" or MODES[map.mode] or map.mode
  item.description = label
  item.category = map.scope and "Files"
    or categories.get(raw, map.desc or label)
  item.text = table.concat({
    item.keys,
    item.mode_name,
    item.category,
    item.description,
    map.scope or "",
    explanation or "",
    map.desc or map.rhs or "",
  }, " ")
  item.preview = { text = detail(item, map, explanation), loc = false }
end

local function format(item, show_category)
  local align = require("snacks.picker.util").align
  local chunks = {}
  if show_category then
    local icon, hl = categories.style(item.category)
    chunks = {
      { icon .. " " .. align(item.category, CATEGORY_WIDTH), hl },
      { "  " },
    }
  end
  return vim.list_extend(chunks, {
    { align(item.keys, 13, { truncate = true }), "SnacksPickerKeymapLhs" },
    { "  " },
    { align(item.mode_name, 8, { truncate = true }), "Comment" },
    { "  " },
    { item.description, "NormalFloat" },
  })
end

local function preview(ctx)
  require("snacks.picker.preview").preview(ctx)
  ctx.preview:set_title(ctx.item.keys)
end

local function vim_commands(picker)
  picker:norm(function()
    picker:close()
    vim.cmd.help("index")
  end)
end

local function add_search_shortcuts(items)
  if not require("iara.config").enabled("features.search") then
    return
  end
  for _, shortcut in ipairs(search_shortcuts) do
    items[#items + 1] = {
      item = {
        lhs = shortcut.key,
        desc = shortcut.label,
        detail = shortcut.detail,
        scope = shortcut.scope or "Find files / Find in files",
      },
    }
  end
end

local function catalog()
  local source = require("snacks.picker.source.vim")
  local items = source.keymaps({
    modes = MAP_MODES,
    global = true,
    ["local"] = true,
    plugs = false,
  })
  add_search_shortcuts(items)
  local groups = { All = {} }
  for _, item in ipairs(items) do
    if add_details(item) ~= false then
      groups[item.category] = groups[item.category] or {}
      table.insert(groups[item.category], item)
    end
  end
  local choices = { "All" }
  for _, category in ipairs(categories.order) do
    local entries = groups[category]
    if entries then
      choices[#choices + 1] = category
      vim.list_extend(groups.All, entries)
    end
  end
  return { groups = groups, choices = choices, current = "All" }
end

local function restore_picker(state, picker, choice, resume_insert)
  if picker.closed then
    return
  end
  if choice and state.current ~= choice then
    state.current = choice
    local icon = categories.style(choice)
    picker.title = choice == "All" and "Keyboard shortcuts"
      or ("Keyboard shortcuts · " .. icon .. " " .. choice)
    picker:find()
  end
  if resume_insert and picker:is_focused() then
    resume_insert(picker)
  elseif picker.input.win.win == vim.api.nvim_get_current_win() then
    -- Snacks starts Insert mode whenever its prompt regains focus.
    vim.cmd.stopinsert()
  end
end

local function category_label(state, category)
  local icon = categories.style(category)
  local active = category == state.current and " ●" or ""
  return ("%s %-" .. CATEGORY_WIDTH .. "s  %3d%s"):format(
    icon,
    category,
    #state.groups[category],
    active
  )
end

local function choose_category(state, picker, insert)
  local resume = vim.startswith(vim.api.nvim_get_mode().mode, "i") and insert
  picker:norm(function()
    vim.ui.select(state.choices, {
      prompt = "Shortcut category",
      format_item = function(category)
        return category_label(state, category)
      end,
    }, function(choice)
      vim.schedule(function()
        restore_picker(state, picker, choice, resume)
      end)
    end)
  end)
end

local function keys(modal, window)
  local result = modal.keys(window)
  result["<F1>"] = { "vim_commands", mode = { "i", "n" } }
  result[CATEGORY_KEY] = { "choose_category", mode = { "i", "n" } }
  for _, name in ipairs({ "s", "v", "<c-s>", "<c-v>", "<c-t>", "<c-q>" }) do
    result[name] = false
  end
  return result
end

local function picker_options(query, shortcuts, modal, layout, state)
  local actions = state:actions()
  actions.vim_commands = vim_commands
  actions.choose_category = function(picker)
    choose_category(shortcuts, picker, actions.iara_insert)
  end
  return {
    title = "Keyboard shortcuts",
    pattern = query,
    show_empty = true,
    finder = function(opts)
      return vim.tbl_filter(function(item)
        return item.item.scope ~= nil
          or item.item.buffer > 0 and opts["local"]
          or item.item.buffer == 0 and opts.global
      end, shortcuts.groups[shortcuts.current])
    end,
    prompt = " ❯ ",
    focus = "list",
    layout = { layout = layout.layout() },
    format = function(item)
      return format(item, shortcuts.current == "All")
    end,
    preview = preview,
    confirm = "focus_preview",
    actions = actions,
    win = {
      input = { keys = keys(modal, "input") },
      list = { keys = keys(modal, "list"), wo = layout.list_wo() },
      preview = PREVIEW_WINDOW,
    },
    on_show = function(picker)
      state:attach(picker)
      state:decorate(picker, HINTS)
    end,
  }
end

local function open_picker(snacks, query)
  local modal = require("iara.features.picker.modal")
  local layout = require("iara.features.picker.layout")
  modal.define_highlights()
  layout.define_highlights()
  local state = modal.new()
  return snacks.picker.keymaps(
    picker_options(query, catalog(), modal, layout, state)
  )
end

function M.open(query)
  local ok, snacks = pcall(require, "snacks")
  if ok and snacks.picker then
    return open_picker(snacks, query)
  end
  vim.cmd.help("index")
end

return M
