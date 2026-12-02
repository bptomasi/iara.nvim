--- Actions available from the Ask AI composer and conversation.
local M = {}

local text_filetypes = {
  [""] = true,
  text = true,
  markdown = true,
  org = true,
  rst = true,
  asciidoc = true,
  typst = true,
}

local prompts = {
  study = {
    { "Summarize the passage", "Summarize the main points of this passage." },
    { "Explain the passage", "Explain this passage in plain language." },
    {
      "Extract key terms",
      "List the key terms in this passage and explain what they mean here.",
    },
    {
      "Make study cards",
      "Create short question-and-answer cards from this passage.",
    },
    {
      "Quiz me",
      "Ask one question about this passage and wait for my answer.",
    },
  },
  editor = {
    { "Explain the selection", "Explain what this selection does." },
    {
      "Review for bugs",
      "Review this selection for bugs and edge cases. Cite the relevant lines.",
    },
    {
      "Suggest tests",
      "Suggest tests for this selection and explain what each would cover.",
    },
    {
      "Trace execution",
      "Walk through this code using a representative input.",
    },
    {
      "Plan a refactor",
      "Suggest a small refactor that keeps the behavior. Explain tradeoffs.",
    },
  },
}

local function templates(popup, edit)
  local result = {}
  if #popup.excerpt == 0 then
    return result
  end
  local study = popup.source == "pdf" or text_filetypes[popup.filetype]
  for _, prompt in ipairs(study and prompts.study or prompts.editor) do
    result[#result + 1] = {
      prompt[1],
      function()
        edit(popup, prompt[2])
      end,
    }
  end
  return result
end

local function items(popup, handlers)
  local result = templates(popup, handlers.edit)
  if popup.requested_size then
    result[#result + 1] = { "Reset window size", handlers.reset_size }
  end
  if #popup.conversation.turns > 0 then
    result[#result + 1] = { "Edit last question", handlers.recall }
    result[#result + 1] = { "Copy conversation", handlers.transcript }
  end
  if handlers.answer(popup) then
    result[#result + 1] = { "Copy latest answer", handlers.copy }
  end
  if popup.state == "running" then
    result[#result + 1] = { "Cancel the answer", handlers.cancel }
  end
  if #popup.excerpt > 0 then
    local label = popup.expanded and "Collapse excerpt" or "Show full excerpt"
    result[#result + 1] = { label, handlers.excerpt }
  end
  result[#result + 1] = {
    popup.autoscroll and "Pause auto-scroll" or "Resume auto-scroll",
    handlers.follow,
  }
  result[#result + 1] = { "Current session", handlers.session }
  result[#result + 1] = { "Model and effort", handlers.model }
  result[#result + 1] = { "Back to editor", handlers.editor }
  if handlers.history then
    result[#result + 1] = { "Search saved history", handlers.history }
  end
  if popup.resolve_backend then
    local codex = popup.conversation.backend == "codex"
    result[#result + 1] = {
      codex and "Switch to Claude" or "Switch to Codex",
      function()
        handlers.backend(popup, codex and "claude" or "codex")
      end,
    }
  end
  return result
end

function M.open(popup, handlers)
  local editing = vim.api.nvim_get_current_win() == popup.input_win
    and vim.fn.mode():sub(1, 1) == "i"
  vim.ui.select(items(popup, handlers), {
    prompt = "Ask AI actions",
    format_item = function(item)
      return item[1]
    end,
  }, function(item)
    if popup.closed then
      return
    end
    if item then
      item[2](popup)
    end
    if editing and vim.api.nvim_get_current_win() == popup.input_win then
      vim.cmd.startinsert()
    end
  end)
end

return M
