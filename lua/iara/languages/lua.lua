--- Lua language policy: lua_ls through native LSP.
---
--- Reads `config.languages.lua`:
---   cmd      absolute argv of the server (personal override, wins)
---   settings map merged over Iara's `Lua` settings
--- The executable is resolved once at setup: personal `cmd`, then the
--- retained Mason artifact, then PATH. Mason never edits PATH and nothing
--- is installed. A missing server disables only Lua LSP, with one notice
--- when a Lua buffer opens. Formatting belongs to features/format_lua.lua.
local M = {}

M.SERVER = "lua_ls"
M.EXECUTABLE = "lua-language-server"
M.FILETYPES = { "lua" }

---Server argv for `settings`, resolved without starting anything.
---Error codes: "invalid_cmd", "not_found".
---@param settings table `config.languages.lua`.
---@return string[]|nil cmd
---@return IaraError|nil err
function M.command(settings)
  return require("iara.core.lsp").server_command(
    "lua",
    M.EXECUTABLE,
    settings.cmd
  )
end

---Server settings for Neovim Lua, merged with `settings.settings`.
---@param settings table
---@return table
function M.server_settings(settings)
  local defaults = {
    Lua = {
      runtime = { version = "LuaJIT" },
      workspace = {
        checkThirdParty = false,
        library = { vim.env.VIMRUNTIME },
      },
      telemetry = { enable = false },
    },
  }
  local user = type(settings.settings) == "table" and settings.settings or {}
  return vim.tbl_deep_extend("force", defaults, user)
end

---Enable lua_ls for eligible Lua buffers, or report why it cannot run.
---@param settings table `config.languages.lua`.
function M.setup(settings)
  local lsp = require("iara.core.lsp")
  local cmd, err = M.command(settings)
  if not cmd then
    lsp.report_unavailable(M.SERVER, M.FILETYPES, err)
    return
  end
  lsp.enable(M.SERVER, {
    cmd = cmd,
    settings = M.server_settings(settings),
  })
end

return M
