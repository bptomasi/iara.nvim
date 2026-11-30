--- Long descriptions for Iara actions, indexed by their mapping description.
--- The same help applies when a mapping is moved to another key.
local M = {}

local DETAILS = {
  ["Delete an empty pair"] = "Between two matching delimiters with nothing"
    .. " inside, removes both. Otherwise deletes the previous character.",
  ["Clear search highlight"] = "Hides highlighting from the last search."
    .. " Use n or N to navigate its matches again.",
  ["Enter command line"] = "Opens the Ex prompt for commands such as"
    .. " :write, :help, or :IaraFiles.",
  ["Save file"] = "Writes the current buffer to its file. Use :write with a"
    .. " filename to save a new unnamed buffer.",
  ["Next buffer"] = "Switches this window to the next listed buffer."
    .. " Use Shift+Tab to go back.",
  ["Previous buffer"] = "Switches this window to the previous listed buffer."
    .. " Use Tab to go forward.",
  ["Close buffer"] = "Removes the current buffer from the list. Save any"
    .. " unsaved changes first.",
  ["New buffer"] = "Creates an empty unnamed buffer in this window."
    .. " Give it a filename when you save.",
  ["Toggle line numbers"] = "Shows or hides absolute line numbers on the"
    .. " left of the current window.",
  ["Toggle relative numbers"] = "Shows or hides the distance from the cursor"
    .. " to each line. Use those numbers with commands such as 5j or 3k.",
  ["Toggle comment"] = "In Visual mode, comments or uncomments the selected"
    .. " lines. In Normal mode, Space / works on the current line and"
    .. " plain gc accepts a motion.",
  ["Keyboard shortcuts"] = "Search by key, action, or mode. Use Ctrl+G to"
    .. " narrow the list to one category and F1 for Neovim's command index.",
  ["Themes"] = "Browse the available themes with a live preview. Confirm"
    .. " to keep the selected theme.",
  ["Toggle language servers"] = "Stops Iara's language servers for this"
    .. " session. Press again to enable them for eligible files.",
  ["Diagnostics to location list"] = "Puts this buffer's diagnostics in"
    .. " the window's location list. Open it with :lopen.",
  ["Go to definition"] = "Opens the source where the symbol under the cursor"
    .. " is defined. Ctrl+O returns to the previous location.",
  ["Go to declaration"] = "Opens the symbol's declaration, such as a"
    .. " prototype in a C header, when the server can locate it.",
  ["Go to type definition"] = "Jumps to the declaration of the symbol's"
    .. " type. Use it to inspect a value's struct, class, or interface.",
  ["Rename symbol"] = "Prompts for a new name and applies edits to references"
    .. " the language server finds across the project.",
  ["Hover documentation"] = "Shows the signature, type, and documentation"
    .. " under the cursor. Press K again to focus the popup.",
  ["Open documentation link"] = "Opens a URL or a link supplied by the"
    .. " language server, such as a Go import's package docs. If there"
    .. " is no link or local file, shows hover documentation when available.",
  ["Signature help"] = "Shows the current call's parameter list and"
    .. " highlights the argument being edited, if the server supports it.",
  ["Next signature"] = "Cycles through the overloads in the signature popup."
    .. " The title shows which signature is active.",
  ["Find files"] = "Searches filenames in the current project. Type parts"
    .. " of the path and press Enter to open a match.",
  ["Find in files (grep)"] = "Searches file contents in the current project."
    .. " Enter opens a match at its line. Alt+R switches literal and regex.",
  ["Find files, including hidden and ignored"] = "Searches filenames across"
    .. " the project with dotfiles and ignored files included.",
  ["Resume the last search"] = "Reopens your previous file or text search"
    .. " with its query, scope, filters, and selection.",
  ["Toggle file explorer"] = "Shows or hides the sidebar file tree."
    .. " Use Space e to open and focus it.",
  ["Focus file explorer"] = "Opens the sidebar file tree if needed and"
    .. " moves focus into it. Use it to browse project files and folders.",
  ["Open directory in Oil"] = "Opens the current file's directory as an"
    .. " editable listing. Edit names or entries, then save to apply them.",
  ["Format Lua with StyLua"] = "Formats the current Lua buffer using StyLua."
    .. " The result stays in the buffer until you save.",
  ["Markdown render toggle"] = "Turns rendered Markdown headings, lists,"
    .. " tables, and other decorations on or off.",
  ["Git changes"] = "Lists staged, unstaged, conflicting, and untracked files."
    .. " The preview follows the active status filter.",
  ["Git diffs"] = "Browses staged, unstaged, and conflicting hunks."
    .. " Enter jumps to the changed lines or opens the patch for deletions.",
  ["Git history"] = "Searches repository commits by message, hash, or author."
    .. " Enter opens the selected commit diff in a read-only tab.",
  ["Git file history"] = "Browses commits that changed the current file,"
    .. " following renames. Enter opens the diff. Alt+D compares against"
    .. " the current buffer, including unsaved edits.",
  ["Git line history"] = "Traces changes to the line under the cursor."
    .. " Enter opens a commit's diff. Alt+D compares with the open buffer.",
  ["Git selection history"] = "Traces changes to the selected lines across"
    .. " commits. Enter opens the chosen diff in a read-only tab.",
  ["Compare Git branches and tags"] = "Select a ref to view committed changes"
    .. " on the current branch since their common ancestor.",
  ["Search Git patches"] = "Searches added and removed lines across commit"
    .. " patches. Use it to find when a string was introduced or deleted.",
  ["Search Git branches"] = "Searches text in local and remote-tracking"
    .. " branch snapshots. Enter opens the matching revision at its line.",
  ["Next hunk"] = "Jumps to the next changed block in the current file."
    .. " In a diff window, follows Neovim's native diff navigation.",
  ["Previous hunk"] = "Jumps to the previous changed block in the current"
    .. " file. In a diff window, follows native diff navigation.",
  ["Preview hunk"] = "Shows added and removed lines for the current Git"
    .. " hunk in a popup.",
  ["Stage hunk"] = "Stages the changed block under the cursor for the next"
    .. " commit. Use it to stage one change in a file with several hunks.",
  ["Reset hunk (discards changes)"] = "Discards the unstaged edits in the"
    .. " current Git hunk and restores that block from the index.",
  ["Blame line"] = "Shows the commit, author, and time associated with the"
    .. " current line, or marks it as uncommitted.",
  ["Close Git revision"] = "Closes the read-only revision or comparison view"
    .. " and returns to the editing tab.",
  ["Toggle main terminal"] = "Shows or hides the project's main shell. The"
    .. " shell keeps running while hidden.",
  ["New terminal at project root"] = "Starts a new shell with the project"
    .. " root as its working directory.",
  ["List terminals of all projects"] = "Lists available terminal sessions"
    .. " across projects. Choose one to bring it into view.",
  ["New terminal in file directory"] = "Starts a shell in the directory"
    .. " containing the current file.",
  ["Main terminal at the side"] = "Opens the main shell on the right side"
    .. " of the current tab.",
  ["Move terminal panel bottom/side"] = "Cycles the terminal panel through"
    .. " bottom, right, top, left, and floating positions. Keeps the same job.",
  ["Choose an agent session"] = "Choose an existing agent session or start"
    .. " one in the current project.",
  ["Toggle agent panel"] = "Shows or hides the active agent sessions."
    .. " Hidden sessions keep running.",
  ["Move agent panel (next position)"] = "Moves the agent panel to its next"
    .. " position while keeping the current session.",
  ["Open Claude Code"] = "Starts or focuses Claude Code in an Iara agent"
    .. " terminal for the current project.",
  ["Open Codex"] = "Starts or focuses Codex in an Iara agent terminal"
    .. " for the current project.",
  ["Preview selection for agent"] = "Previews the selected text and its"
    .. " file location. Press y to copy it for pasting into an agent.",
  ["Preview file reference for agent"] = "Shows a reference to the current"
    .. " file on disk. Press y to copy it for pasting into an agent.",
  ["Ask AI about the selection"] = "Opens a question box for the selected"
    .. " text. Enter sends the question and shows the answer alongside it.",
  ["Ask Claude about the selection"] = "Opens Ask AI with Claude as the"
    .. " backend for the selected text.",
  ["Close the Ask AI popup"] = "Closes the entire Ask AI workspace and"
    .. " cancels any answer in progress.",
  ["Copy the answer"] = "Copies the current answer to the clipboard.",
  ["Switch popup window"] = "Moves between the question and answer panes.",
  ["Ask"] = "Sends the question or follow-up with the selected text.",
  ["New line"] = "Inserts a line break in the question. Enter submits it.",
  ["Edit the question"] = "Focuses the question pane in Insert mode.",
  ["Show or collapse the excerpt"] = "Expands or collapses the original"
    .. " selection shown above the answer.",
  ["Search structured keys"] = "Finds keys or nested paths in the current"
    .. " structured document and jumps to the chosen result.",
  ["Search YAML key"] = "Type a key name or a nested path such as"
    .. " server.http.port, then press Enter to jump to it.",
  ["Copy structured path"] = "Copies the path of the value under the"
    .. " cursor, including parent keys and array indices.",
  ["Show structured path"] = "Shows the nested path of the value at the"
    .. " cursor, including parent keys and array indices.",
  ["Toggle structured breadcrumb"] = "Shows or hides the JSON path"
    .. " displayed as you move the cursor.",
  ["Next PDF page"] = "Jumps to the next page. A count with ]p advances"
    .. " that many pages.",
  ["Previous PDF page"] = "Jumps to the previous page. A count with [p moves"
    .. " back that many pages.",
  ["First PDF page"] = "Jumps to the beginning of the document.",
  ["Go to PDF page or last page"] = "Jumps to the last page. Prefix G with"
    .. " a number to go directly to that page.",
  ["Go to PDF page by number"] = "Prompts for a page number."
    .. " You can also type : followed by the page number and press Enter.",
  ["Open PDF contents"] = "Shows the PDF's sections. Press Enter to jump.",
  ["Search PDF forward"] = "Finds literal text forward through the document.",
  ["Search PDF backward"] = "Finds literal text backward through the document.",
  ["Next PDF search match"] = "Repeats the last PDF search in its direction.",
  ["Previous PDF search match"] = "Repeats the last PDF search in reverse.",
  ["Clear PDF selection or search highlights"] = "Clears the selection or hides"
    .. " PDF search highlights.",
  ["Scroll PDF"] = "Moves vertically through the document. With keyboard"
    .. " scrolling, hold j or k for normal speed, or tap twice and hold"
    .. " the second press for six lines per repeat.",
  ["Scroll PDF quickly"] = "Moves six lines for each press or repeat."
    .. " Use J to move down and K to move up.",
  ["Pan PDF horizontally"] = "Moves across the zoomed page in the current"
    .. " pane. Use it to reach content beyond either edge.",
  ["Zoom in PDF"] = "Magnifies the PDF in the current pane. Use h or l"
    .. " to reach text outside the visible width.",
  ["Zoom out PDF"] = "Reduces magnification in the current pane to show"
    .. " more of the page.",
  ["Reset PDF zoom"] = "Restores the page's default fit in the current pane.",
  ["Close PDF"] = "Closes the document buffer.",
  ["Next item"] = "Highlights the next item on the start screen.",
  ["Previous item"] = "Highlights the previous item on the start screen.",
  ["Run the item"] = "Opens the file or runs the action selected on the"
    .. " start screen.",
  ["Edit a new file"] = "Opens an unnamed buffer and enters Insert mode.",
}

local function generated(desc, mode)
  if desc:match("^Insert ..$") then
    return "Inserts both delimiters and places the cursor between them"
      .. " at a pairing position. Use Backspace inside an empty pair to"
      .. " remove both."
  end
  if vim.startswith(desc, "Close or skip ") then
    return "Moves past the matching closer if it is already under the"
      .. " cursor. Otherwise inserts a closer."
  end
  if desc:match("^Go to .+ window$") then
    if mode == "t" then
      return "Moves focus in that direction. If there is no adjacent"
        .. " window, passes the key to the terminal program."
    end
    return "Moves focus to the adjacent split in that direction."
  end
end

function M.get(desc, mode)
  return DETAILS[desc] or generated(desc, mode)
end

return M
