--- Activate shared language servers using nvim-lspconfig's defaults.
local M = {}

local config = require("iara.config")
local lsp = require("iara.core.lsp")

local SERVERS = {
  { language = "go", name = "gopls", command = { "gopls" } },
  {
    language = "bash",
    name = "bashls",
    command = { "bash-language-server", "start" },
  },
  { language = "c", name = "clangd", command = { "clangd" } },
  { language = "rust", name = "rust_analyzer", command = { "rust-analyzer" } },
  {
    language = "typescript",
    name = "ts_ls",
    command = { "typescript-language-server", "--stdio" },
  },
  {
    language = "python",
    name = "pyright",
    command = { "pyright-langserver", "--stdio" },
    mason_package = "pyright",
  },
}

local function setup_server(server, settings)
  local cmd, err = lsp.server_command(
    server.language,
    server.command[1],
    settings.cmd,
    server.mason_package
  )
  if not cmd then
    local base = vim.lsp.config[server.name]
    lsp.report_unavailable(server.name, base.filetypes, err)
    return
  end
  if settings.cmd == nil then
    vim.list_extend(cmd, server.command, 2)
  end
  local overrides = { cmd = cmd }
  if type(settings.settings) == "table" then
    overrides.settings = settings.settings
  end
  lsp.enable(server.name, overrides)
end

function M.setup()
  lsp.setup()
  if config.enabled("languages.lua") then
    require("iara.languages.lua").setup(config.get("languages.lua"))
  end
  for _, server in ipairs(SERVERS) do
    local capability = "languages." .. server.language
    if config.enabled(capability) then
      setup_server(server, config.get(capability))
    end
  end
end

return M
