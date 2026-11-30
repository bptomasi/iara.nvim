-- Server definitions (lsp/*.lua) for native vim.lsp.config/enable. The
-- legacy require("lspconfig") framework is not used. Loaded before the
-- first file buffer so definitions and capabilities exist before
-- activation; language files decide which servers run.
return {
  "neovim/nvim-lspconfig",
  event = { "BufReadPre", "BufNewFile" },
  dependencies = { "hrsh7th/cmp-nvim-lsp" },
  config = function()
    require("iara.languages").setup()
  end,
}
