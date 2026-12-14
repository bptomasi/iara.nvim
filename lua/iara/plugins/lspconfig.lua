-- Server definitions (lsp/*.lua) for native vim.lsp.config/enable. The
-- legacy require("lspconfig") framework is not used. Load on the first
-- filetype served by one of Iara's language configurations.
local filetypes = {
  "lua",
  "go",
  "gomod",
  "gowork",
  "gotmpl",
  "bash",
  "sh",
  "c",
  "c.doxygen",
  "cpp",
  "cpp.doxygen",
  "objc",
  "objcpp",
  "cuda",
  "rust",
  "javascript",
  "javascriptreact",
  "typescript",
  "typescriptreact",
  "python",
}

return {
  "neovim/nvim-lspconfig",
  lazy = true,
  init = function(plugin)
    vim.api.nvim_create_autocmd("FileType", {
      pattern = filetypes,
      callback = function(args)
        vim.api.nvim_del_autocmd(args.id)
        -- vim.lsp.enable already activates existing buffers. Avoid a full
        -- FileType replay, which would reload their ftplugins and syntax.
        require("lazy").load({ plugins = { plugin.name } })
      end,
    })
  end,
  dependencies = { "hrsh7th/cmp-nvim-lsp" },
  config = function()
    require("iara.languages").setup()
  end,
}
