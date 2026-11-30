--- Explain Neovim mappings whose descriptions are function names or commands.
local M = {}

local LSP = {
  ["vim.lsp.codelens.run()"] = {
    "Run Code Lens",
    "Runs a server-provided action for the current line, such as running a"
      .. " test or showing references. The server must support Code Lens.",
  },
  ["vim.lsp.buf.document_symbol()"] = {
    "List symbols in this file",
    "Lists functions, methods, types, and other symbols in this file."
      .. " Choose an entry to jump to its location.",
  },
  ["vim.lsp.buf.type_definition()"] = {
    "Go to type definition",
    "Jumps to the definition of the type of the symbol under the cursor.",
  },
  ["vim.lsp.buf.implementation()"] = {
    "Go to implementation",
    "Finds implementations of the symbol under the cursor, such as the"
      .. " concrete types implementing a Go interface.",
  },
  ["vim.lsp.buf.references()"] = {
    "Find symbol references",
    "Lists locations the server finds that use the symbol under the cursor."
      .. " Use the list to see where a change might have an effect.",
  },
  ["vim.lsp.buf.code_action()"] = {
    "Show code actions",
    "Lists actions for the cursor or selection, such as fixing a diagnostic,"
      .. " adding an import, or applying a refactor. Choose one to apply it.",
  },
  ["vim.lsp.buf.rename()"] = {
    "Rename symbol",
    "Prompts for a new name and updates the references the server finds.",
  },
  ["vim.lsp.buf.signature_help()"] = {
    "Show signature help",
    "Shows the current call's parameters and highlights the active argument"
      .. " when the server supports signature help.",
  },
}

local BUILTIN = {
  [":help v_star-default"] = {
    "Search forward for the selection",
    "Uses the selected text as the search pattern and finds its next match."
      .. " Use n or N to continue searching.",
  },
  [":help v_#-default"] = {
    "Search backward for the selection",
    "Uses the selected text as the search pattern and finds its previous"
      .. " match. Use n or N to continue searching.",
  },
  [":help Y-default"] = {
    "Yank to the end of the line",
    "Copies from the cursor to the end of the current line."
      .. " Use yy to copy the whole line.",
  },
  [":help CTRL-L-default"] = {
    "Redraw the screen",
    "Refreshes the display, clears search highlighting, and updates diffs.",
  },
  [":help i_CTRL-U-default"] = {
    "Delete back to the start of inserted text",
    "Deletes back to the start of the current insertion or line."
      .. " Creates an undo point before the deletion.",
  },
  [":help i_CTRL-W-default"] = {
    "Delete the previous word",
    "Deletes the word before the cursor and creates an undo point first.",
  },
  [":help &-default"] = {
    "Repeat the last substitution",
    "Repeats the last :substitute on the current line with the same flags."
      .. " An Ex range can apply it to more lines.",
  },
  [":help v_Q-default"] = {
    "Repeat the last macro on the selection",
    "In a linewise Visual selection, runs the last recorded macro once"
      .. " per selected line.",
  },
  [":help v_@-default"] = {
    "Run a register macro on the selection",
    "In a linewise Visual selection, type a register name to run that"
      .. " macro once per selected line.",
  },
  ["vim.snippet.jump if active, otherwise <Tab>"] = {
    "Next snippet field",
    "Moves to the next placeholder of an active snippet. Otherwise sends Tab.",
  },
  ["vim.snippet.jump if active, otherwise <S-Tab>"] = {
    "Previous snippet field",
    "Moves to the previous placeholder of an active snippet."
      .. " Otherwise sends Shift+Tab.",
  },
}

local NAVIGATION = {
  [":cprevious"] = "Previous quickfix entry",
  [":cnext"] = "Next quickfix entry",
  [":crewind"] = "First quickfix entry",
  [":clast"] = "Last quickfix entry",
  [":cpfile"] = "Previous file in quickfix",
  [":cnfile"] = "Next file in quickfix",
  [":lprevious"] = "Previous location-list entry",
  [":lnext"] = "Next location-list entry",
  [":lrewind"] = "First location-list entry",
  [":llast"] = "Last location-list entry",
  [":lpfile"] = "Previous file in the location list",
  [":lnfile"] = "Next file in the location list",
  [":previous"] = "Previous file in the argument list",
  [":next"] = "Next file in the argument list",
  [":rewind"] = "First file in the argument list",
  [":last"] = "Last file in the argument list",
  [":tprevious"] = "Previous matching tag",
  [":tnext"] = "Next matching tag",
  [":trewind"] = "First matching tag",
  [":tlast"] = "Last matching tag",
  [":ptprevious"] = "Preview the previous matching tag",
  [":ptnext"] = "Preview the next matching tag",
  [":bprevious"] = "Previous listed buffer",
  [":bnext"] = "Next listed buffer",
  [":brewind"] = "First listed buffer",
  [":blast"] = "Last listed buffer",
}

local function navigation_help(desc)
  local prefix = desc:sub(2, 2)
  if prefix == "c" then
    return "Navigate matches from a search, build, or other quickfix task."
      .. " Use :copen to inspect the whole list."
  end
  if prefix == "l" and desc ~= ":last" then
    return "Navigate the current window's location list."
      .. " Use :lopen to inspect it."
  end
  if prefix == "t" or vim.startswith(desc, ":pt") then
    return "Choose among the matches for the last tag lookup."
  end
  if prefix == "b" then
    return "Switch buffers in this window. Use :ls to see listed buffers."
  end
  return "Navigate the files in the argument list. Use :args to see the list."
end

function M.get(desc)
  local entry = LSP[desc] or BUILTIN[desc]
  if entry then
    return entry[1], entry[2]
  end
  local label = NAVIGATION[desc]
  if label then
    return label, navigation_help(desc)
  end
end

return M
