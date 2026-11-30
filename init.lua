-- Iara entry point. It works both as the configuration directory
-- (NVIM_APPNAME=iara) and through `nvim -u /path/to/iara/init.lua`, so the
-- directory holding this file is added to 'runtimepath' when missing.
vim.g.iara_startup_hrtime = vim.uv.hrtime() -- start screen startup time
-- Byte-compiled module cache. lazy.nvim enables it too, but only after
-- the options, theme, and core steps have loaded about 30 modules from
-- source; enabling it first saves about 1 ms per start (FU-V12-PERF).
vim.loader.enable()
local source = debug.getinfo(1, "S").source:gsub("^@", "")
local iara_dir = vim.fn.fnamemodify(source, ":p:h")
local real_dir = vim.uv.fs_realpath(iara_dir) or iara_dir

-- Keep runtime lookups on the same release after current is switched.
local after = real_dir .. "/after"
for _, entry in ipairs(vim.opt.runtimepath:get()) do
  local resolved = vim.uv.fs_realpath(entry)
  if entry ~= real_dir and resolved == real_dir then
    vim.opt.runtimepath:remove(entry)
  elseif
    entry ~= after
    and vim.endswith(entry, "/after")
    and vim.uv.fs_realpath(vim.fs.dirname(entry)) == real_dir
  then
    vim.opt.runtimepath:remove(entry)
    vim.opt.runtimepath:append(after)
  end
end
vim.opt.runtimepath:prepend(real_dir)

-- A defect in composition itself must still leave native editing usable.
local ok, problem = xpcall(function()
  require("iara.core.lazy").pin_release()
  require("iara").setup()
end, debug.traceback)
if not ok then
  vim.g.iara_mode = "safe"
  vim.notify(
    "Iara: startup failed; using native editing:\n" .. problem,
    vim.log.levels.ERROR
  )
end
