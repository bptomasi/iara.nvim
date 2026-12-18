--- Median latencies and peak RSS, measured in isolated processes.
local clock = vim.uv.hrtime
local root = vim.fn.getcwd()
vim.opt.runtimepath:prepend(root)
local function measure(name, iterations, budget, work)
  local samples = {}
  for index = 1, iterations do
    local start = clock()
    work(index)
    samples[index] = (clock() - start) / 1e6
  end
  table.sort(samples)
  local median = samples[math.ceil(#samples / 2)]
  print(("%-28s %8.2f ms  (budget %d ms)"):format(name, median, budget))
  assert(median < budget, name .. " exceeded latency budget")
end

local function startup(index)
  local dir = vim.env.IARA_BENCH
  if index then
    dir = dir .. "/cold-" .. index
  end
  local result = vim
    .system({
      vim.v.progpath,
      "--headless",
      "-i",
      "NONE",
      "-u",
      root .. "/init.lua",
      "README.md",
      "+if !exists('g:iara_mode') || g:iara_mode ==# 'safe' | cquit | endif",
      "+qa!",
    }, {
      env = {
        NVIM_APPNAME = "iara-benchmark",
        XDG_CACHE_HOME = dir,
        XDG_STATE_HOME = dir,
        XDG_CONFIG_HOME = dir,
        XDG_DATA_HOME = dir,
      },
    })
    :wait(10000)
  assert(result.code == 0, result.stderr)
end

local function switch_buffers()
  require("iara.core.options").setup({ options = {} })
  require("iara.core.root").setup({})
  require("iara.core.eligibility").setup({})
  require("iara.core.reconcile").setup({})
  local buffers = {}
  for _, path in ipairs({ "README.md", "GUIDE.md", "init.lua" }) do
    local buf = vim.fn.bufadd(path)
    vim.fn.bufload(buf)
    table.insert(buffers, buf)
  end
  measure("Buffer switch", 101, 15, function(i)
    vim.api.nvim_set_current_buf(buffers[1 + i % #buffers])
  end)
end

local function many_buffers()
  local dir = vim.env.IARA_BENCH
  local tabline = require("iara.core.tabline")
  for i = 1, 500 do
    vim.cmd.badd({
      args = { dir .. "/test-" .. i .. ".lua" },
      magic = { file = false, bar = false },
    })
  end
  vim.cmd.buffer(vim.fn.bufnr(dir .. "/test-250.lua"))
  measure("100 tabline draws (500 files)", 9, 80, function()
    for _ = 1, 100 do
      assert(tabline.render():find("test-250.lua", 1, true))
    end
  end)
end

local function quickfix()
  local dir = vim.env.IARA_BENCH
  local project =
    { path = dir, worktree_id = "cwd:" .. dir, provenance = "cwd" }
  local sessions = require("iara.features.search.session")
  local session = sessions.new({ mode = "content" }, project)
  session:close()
  local records = {}
  assert(vim.fn.writefile({ ("word "):rep(200) }, dir .. "/words") == 0)
  for i = 1, 200 do
    records[i] = {
      kind = "occurrence",
      root = dir,
      path = "words",
      row = 0,
      byte_start = (i - 1) * 5,
      byte_end = i * 5 - 1,
    }
  end
  measure("Quickfix (200 matches)", 9, 40, function()
    session:to_quickfix(records, "words")
    assert(vim.fn.getqflist({ size = 1 }).size == #records)
  end)
end

local function diff_preview()
  local preview = require("iara.extras.ai.proposal").preview
  local lines, parts = {}, { "```diff", "--- a/file", "+++ b/file" }
  for i = 1, 20000 do
    lines[i] = "original " .. i
  end
  for i = 100, #lines, 100 do
    table.insert(parts, ("@@ -%d +%d @@"):format(i, i))
    table.insert(parts, "-" .. lines[i])
    table.insert(parts, "+new " .. i)
  end
  table.insert(parts, "```")
  local answer = table.concat(parts, "\n")
  measure("Preview 200 hunks", 9, 40, function()
    local result = assert(preview(answer, "file", lines))
    assert(#result == #lines and result[20000] == "new 20000")
  end)
end

local function picker()
  local fuzzy = require("iara.features.search.fuzzy")
  local files = {}
  for i = 1, 10000 do
    files[i] = ("src/module-%d/main.lua"):format(i)
  end
  measure("Rank 10k file names", 7, 150, function()
    local complete = false
    fuzzy.match("main", files, {
      limit = 100,
      on_done = function()
        complete = true
      end,
    })
    assert(vim.wait(3000, function()
      return complete
    end, 1))
  end)
end

local function search_burst()
  local sessions = require("iara.features.search.session")
  local proc = require("iara.core.proc")
  local dir = vim.env.IARA_BENCH .. "/search"
  vim.fn.mkdir(dir, "p")
  local project =
    { path = dir, worktree_id = "cwd:" .. dir, provenance = "cwd" }
  for i = 1, 100 do
    assert(vim.fn.writefile({ "hello" }, dir .. "/item-" .. i) == 0)
  end
  local peak = 0
  measure("Search while typing", 5, 500, function()
    local session = sessions.new({ mode = "files", query = "i" }, project)
    for _, query in ipairs({ "it", "item", "item-100" }) do
      session:update({ query = query })
      peak = math.max(peak, proc.active_count())
    end
    assert(vim.wait(3000, function()
      local files = session:snapshot().files
      return files.lane.state ~= "loading" and #files.records == 1
    end, 1))
    session:close()
    assert(
      vim.wait(1000, function()
        return proc.active_count() == 0
      end, 1),
      "search left live jobs"
    )
  end)
  print(("Peak search jobs sampled during typing: %d"):format(peak))
end

local function pdf()
  local path = vim.env.IARA_BENCH .. "/page.ppm"
  local line = ("\255"):rep(2400) .. ("\0"):rep(600)
  local file = assert(io.open(path, "wb"))
  assert(file:write("P6\n1000 1416\n255\n", line:rep(1416)))
  assert(file:close())
  local encode = require("iara.features.pdf.sixel_ppm")
  measure("PDF RGB to Sixel", 7, 200, function()
    assert(encode(path, 1000, 1416, 1000))
  end)
end

assert(vim.env.IARA_BENCH)
measure("Startup (empty profile)", 5, 750, startup)
startup()
measure("Startup (warm profile)", 7, 600, function()
  startup()
end)
switch_buffers()
picker()
search_burst()
diff_preview()
pdf()
many_buffers()
quickfix()
local peak = vim.uv.getrusage().maxrss / 1024
print(("Benchmark peak RSS %.1f MiB"):format(peak))
assert(peak < 256, "benchmark memory budget exceeded")
