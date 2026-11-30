--- Actions available from the Ask AI composer and conversation.
local M = {}

local prompts = {
  pdf = {
    { "Summarize the passage", "Summarize the main points of this passage." },
    { "Explain the passage", "Explain this passage in plain language." },
    {
      "Extract key terms",
      "List the key terms in this passage and explain what they mean here.",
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
  },
}

local function items(popup, handlers)
  local result = {}
  for _, prompt in ipairs(prompts[popup.source] or prompts.editor) do
    result[#result + 1] = {
      prompt[1],
      function()
        handlers.edit(popup, prompt[2])
      end,
    }
  end
  if #popup.conversation.turns > 0 then
    result[#result + 1] = { "Edit last question", handlers.recall }
    result[#result + 1] = { "Copy conversation", handlers.transcript }
  end
  if handlers.answer(popup) then
    result[#result + 1] = { "Copy latest answer", handlers.copy }
  end
  result[#result + 1] = {
    popup.expanded and "Collapse excerpt" or "Show full excerpt",
    handlers.excerpt,
  }
  result[#result + 1] = {
    popup.autoscroll and "Pause auto-scroll" or "Resume auto-scroll",
    handlers.follow,
  }
  result[#result + 1] = { "Session and history", handlers.session }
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
