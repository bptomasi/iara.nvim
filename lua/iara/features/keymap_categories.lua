--- Categories for both leader groups and standalone shortcuts.
local M = {}

local icons = require("iara.core.icons")

M.order = {
  "Editor",
  "Files",
  "Git",
  "LSP",
  "Diagnostics",
  "Terminal",
  "Agents",
  "Markdown",
  "Structured",
  "PDF",
  "Help",
}

local STYLE = {
  All = { "\u{f00a}", "Special" },
  Editor = { "\u{f121}", "NormalFloat" },
  Files = { icons.FOLDER, "Directory" },
  Git = { icons.GIT_BRANCH, "Special" },
  LSP = { icons.LSP, "DiagnosticInfo" },
  Diagnostics = { icons.WARNING, "DiagnosticWarn" },
  Terminal = { icons.TERMINAL, "DiagnosticOk" },
  Agents = { icons.AGENT, "DiagnosticHint" },
  Markdown = { "\u{f48a}", "DiagnosticInfo" },
  Structured = { "\u{f0c8b}", "DiagnosticHint" },
  PDF = { "\u{f0226}", "DiagnosticWarn" },
  Help = { "\u{f11c}", "DiagnosticInfo" },
}

function M.style(category)
  return unpack(STYLE[category])
end

local LEADER_GROUPS = {
  a = "Agents",
  d = "Files",
  e = "Files",
  f = "Files",
  g = "Git",
  m = "Markdown",
  s = "Diagnostics",
  t = "Terminal",
  w = "Help",
  y = "Structured",
  ["?"] = "Help",
}

local LEADER_KEYS = {
  D = "LSP",
  ra = "LSP",
  ul = "LSP",
  th = "Editor",
}

local ACTIONS = {
  { "^vim%.lsp%.", "LSP" },
  { "^go to definition", "LSP" },
  { "^go to declaration", "LSP" },
  { "^go to type definition", "LSP" },
  { "^hover documentation", "LSP" },
  { "^open documentation link", "LSP" },
  { "^signature help", "LSP" },
  { "^next signature", "LSP" },
  { "^show signature", "LSP" },
  { "^show documentation", "LSP" },
  { "^rename symbol", "LSP" },
  { "%f[%w]diagnostics?%f[%W]", "Diagnostics" },
  { "%f[%w]pdf%f[%W]", "PDF" },
  { "%f[%w]hunk%f[%W]", "Git" },
  { "^git", "Git" },
  { "^find files", "Files" },
  { "file explorer", "Files" },
  { "^terminal", "Terminal" },
  { "^open terminal", "Terminal" },
}

function M.get(raw, description)
  local leader = vim.keycode(vim.g.mapleader or "\\")
  if leader ~= "" and vim.startswith(raw, leader) then
    local suffix = raw:sub(#leader + 1)
    local category = LEADER_KEYS[suffix] or LEADER_GROUPS[suffix:sub(1, 1)]
    if category then
      return category
    end
  end
  local desc = description:lower()
  for _, action in ipairs(ACTIONS) do
    if desc:find(action[1]) then
      return action[2]
    end
  end
  return "Editor"
end

return M
