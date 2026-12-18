local helpers = require("helpers")
local eq = MiniTest.expect.equality
local child = helpers.new_child()
local file, log

local function executable(path, body)
  helpers.write_file(path, "#!/bin/sh\nset -eu\n" .. body)
  assert(vim.uv.fs_chmod(path, 493))
end

local PDF_TEXT = [[
test "$6" = "$IARA_TEST_PDF"
if [ "$5" = -tsv ]; then
  printf '1\t%s\t0\t0\t0\t0\t0\t0\t100\t100\t-1\t###PAGE###\n' "$2"
  printf '4\t%s\t0\t0\t0\t0\t15\t12\t50\t6\t-1\t###LINE###\n' "$2"
  printf '5\t%s\t0\t0\t0\t0\t15\t12\t50\t6\t100\tFirst line\n' "$2"
  printf '4\t%s\t0\t0\t1\t0\t15\t25\t50\t6\t-1\t###LINE###\n' "$2"
  printf '5\t%s\t0\t0\t1\t0\t15\t25\t50\t6\t100\tSecond line\n' "$2"
  exit 0
fi
printf '%s\n' "$2" >>"$IARA_TEST_PDF_LOG"
if [ "$2" = 2 ] && [ "${IARA_TEST_PDF_SLOW:-}" = yes ]; then sleep 5; fi
printf 'Text of page %s\n\f' "$2"
]]

local function setup()
  local dir = helpers.temp_dir()
  file = dir .. "/sample 100%.PDF"
  log = dir .. "/pages.log"
  helpers.write_file(file, "%PDF fixture")
  executable(
    dir .. "/pdfinfo",
    [[
test "$3" = "$IARA_TEST_PDF"
count=${IARA_TEST_PDF_PAGES:-3}
printf 'Title: Fixture\nPages: %s\n' "$count"
if [ "${IARA_TEST_PDF_LANDSCAPE:-}" = yes ]; then
  for page in $(seq "$count"); do
    printf 'Page %s size: 960 x 540 pts\n' "$page"
  done
fi
]]
  )
  executable(dir .. "/pdftotext", PDF_TEXT)
  child.restart({ "-u", helpers.minimal_init })
  child.lua(
    [[
    local dir, file, log = ...
    vim.env.PATH = dir .. ":" .. vim.env.PATH
    vim.env.IARA_TEST_PDF = file
    vim.env.IARA_TEST_PDF_LOG = log
    require("iara.features.pdf").setup()
  ]],
    { dir, file, log }
  )
end

local function lines()
  return child.api.nvim_buf_get_lines(0, 0, -1, false)
end

local function wait_page(page)
  local text = "Text of page " .. page
  eq(
    vim.wait(5000, function()
      return vim.tbl_contains(lines(), text)
    end, 20),
    true
  )
end

local function open()
  child.lua("vim.cmd('IaraPDF ' .. vim.fn.fnameescape(...))", { file })
end

local T = MiniTest.new_set({
  hooks = { pre_case = setup, post_once = child.stop },
})

T["IaraPDF opens the exact path and navigates a read-only copy"] = function()
  eq(child.lua_get("package.loaded['iara.features.pdf.view'] == nil"), true)
  open()
  wait_page(1)
  local buf = child.api.nvim_get_current_buf()
  eq(child.api.nvim_buf_get_name(buf), file)
  eq(child.bo.filetype, "iara-pdf")
  eq(child.bo.modifiable, false)
  child.type_keys("2j")
  wait_page(3)
  child.type_keys("j")
  eq(vim.fn.readfile(log), { "1", "3" })
  child.type_keys("gg")
  wait_page(1)
  child.type_keys("q")
  eq(child.api.nvim_buf_is_valid(buf), false)
  eq(vim.fn.readfile(file), { "%PDF fixture" })
end

T["the file picker opens PDFs and page changes cancel renders"] = function()
  child.lua(
    [[
    vim.env.IARA_TEST_PDF_SLOW = "yes"
    require("iara.features.picker.open").jump({ path = ... })
  ]],
    { file }
  )
  wait_page(1)
  child.type_keys("j")
  eq(
    vim.wait(2000, function()
      return #vim.fn.readfile(log) == 2
    end, 20),
    true
  )
  child.type_keys("j")
  wait_page(3)
  eq(vim.fn.readfile(log), { "1", "2", "3" })
end

T["a cancelled text page is requested again after reversing"] = function()
  open()
  wait_page(1)
  child.lua([[
    local source = require("iara.features.pdf.source")
    local original = source.text
    source.text = function(_, page, callback)
      assert(page == 2)
      source.text = original
      _G.cancelled = callback
      return { cancel = function() end }
    end
  ]])
  child.type_keys("j", "j", "k")
  child.lua("_G.cancelled(nil, nil)")
  wait_page(2)
  eq(vim.fn.readfile(log), { "1", "2" })
end

T["jumps to a numbered text page by prompt or count"] = function()
  open()
  wait_page(1)
  child.lua([[
    vim.ui.input = function(_, callback) _G.answer_page = callback end
  ]])
  child.type_keys("gp")
  child.lua([[_G.answer_page(" 2 ")]])
  wait_page(2)
  child.type_keys("G")
  wait_page(3)
  child.type_keys("2G")
  wait_page(2)
  child.type_keys("gp")
  child.lua([[_G.answer_page(nil)]])
  wait_page(2)
  eq(vim.fn.readfile(log), { "1", "2", "3", "2" })
end

T["a numeric command jumps to a page only in a PDF buffer"] = function()
  open()
  wait_page(1)
  child.type_keys(":2<CR>")
  wait_page(2)
  child.type_keys(":3<Esc>")
  child.type_keys(":2,3<CR>")
  eq(child.api.nvim_win_get_cursor(0)[1], 3)
  eq(vim.fn.readfile(log), { "1", "2" })

  child.cmd("enew")
  child.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
  child.type_keys(":2<CR>")
  eq(child.api.nvim_win_get_cursor(0)[1], 2)
end

T["search matches Unicode across lines and drops stale work"] = function()
  local found = child.lua([[
    local Search = require("iara.features.pdf.search")
    local source = require("iara.features.pdf.source")
    local callbacks, cancelled = {}, 0
    source.search_pages = function(_, first, last, _, done)
      callbacks[#callbacks + 1] = { first, last, done }
      return { cancel = function() cancelled = cancelled + 1 end }
    end
    vim.o.ignorecase, vim.o.smartcase = true, true
    local old = Search.new("fixture", 12, "earlier", false, function()
      return true
    end)
    old:move(1, 1, 1, 1, 1, true, function()
      error("cancelled search moved the cursor")
    end)
    old:cancel()
    local search = Search.new("fixture", 12, "café .linha", false,
      function() return true end)
    local result
    search:move(1, 1, 1, 1, 1, true, function(match, page)
      result = { match, page }
    end)
    callbacks[1][3]({ [1] = { "earlier" } })
    callbacks[2][3]({ [3] = { "  CAFÉ", ".LINHA" } })
    return { cancelled, callbacks[2][2], result }
  ]])
  eq(found, {
    1,
    8,
    {
      {
        { line = 1, col = 2, end_col = 7 },
        { line = 2, col = 0, end_col = 6 },
      },
      3,
    },
  })
end

local function mock_poppler()
  executable(
    vim.fs.dirname(file) .. "/pdftoppm",
    [[
format=ppm
if [ "$5" = "-png" ]; then format=png; fi
prefix=
progress=no
for arg do
  path=$prefix
  prefix=$arg
  if [ "$arg" = -progress ]; then progress=yes; fi
done
test "$path" = "$IARA_TEST_PDF"
printf '%s %s\n' "$2" "$4" >>"$(dirname "$path")/renders.log"
if [ "$2" = "$4" ]; then
  printf '%s' "$2" >"$prefix.$format"
else
  if [ "${IARA_TEST_PDF_SLOW_BATCH:-}" = yes ]; then sleep 5; fi
  for page in $(seq "$2" "$4"); do
    if [ "${IARA_TEST_PDF_STREAM_BATCH:-}" = yes ]; then
      for attempt in $(seq 1 200); do
        if [ -f "$(dirname "$path")/release-$page" ]; then break; fi
        sleep .02
      done
    fi
    target="$prefix-$page.$format"
    printf '%s' "$page" >"$target"
    if [ "$progress" = yes ]; then
      printf '%s %s %s\n' "$page" "$4" "$target" >&2
    fi
  done
fi
]]
  )
end

local function mock_graphics()
  mock_poppler()
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    graphics.available = function() return true end
    graphics.size = function()
      return { cell_height = 20, cell_width = 10 }
    end
    _G.drawings, _G.preview_tops, _G.paint_controls = {}, {}, {}
    graphics.picture = function(path, win, _, rect)
      local key = ("%d:%s"):format(win, vim.fs.basename(path))
      _G.drawings[key] = {
        path = path, win = win, rect = {
          x = rect.x, width = rect.width, visible = rect.visible_width,
          offset = rect.offset,
          raster_pixels = rect.raster_pixels,
          scrollbar = rect.scrollbar and rect.scrollbar(),
        },
      }
      _G.preview_tops[key] = rect.topline
      _G.paint_controls[key] = {
        bar = rect.scrollbar, ready = rect.on_ready,
        fault = rect.on_error,
        marks = rect.selection, monochrome = rect.monochrome,
        win = win, slot = rect.selection_slot,
      }
      return { clear = function()
        _G.drawings[key], _G.preview_tops[key] = nil, nil
        _G.paint_controls[key] = nil
      end }
    end
    vim.o.laststatus = 3
  ]])
end

local function drawings()
  return child.lua_get("vim.tbl_values(_G.drawings)")
end

local function wait_drawings(predicate)
  eq(
    vim.wait(5000, function()
      return predicate(drawings())
    end, 20),
    true
  )
end

local graphical = MiniTest.new_set({ hooks = { pre_case = mock_graphics } })
T["graphics"] = graphical

local function wait_search_mark(first_kind, second_kind)
  wait_drawings(function()
    return child.lua_get(
      [[
      (function(first, second)
        for _, control in pairs(_G.paint_controls) do
          local marks = control.marks and control.marks()
          if marks and #marks == 2 and marks[1].kind == first
            and marks[2].kind == second and marks[1].left < marks[1].right then
            return true
          end
        end
        return false
      end)(...)
    ]],
      { first_kind, second_kind }
    )
  end)
end

graphical["search highlights follow zoom and repeated navigation"] = function()
  child.lua([[
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return true end
    vim.ui.input = function(_, cb) cb("line") end
  ]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("/")
  wait_search_mark("match", "search")
  child.type_keys("n")
  wait_search_mark("search", "match")
  local width = drawings()[1].rect.width
  child.type_keys("++")
  wait_drawings(function(items)
    return #items > 0 and items[1].rect.width > width
  end)
  wait_search_mark("search", "match")
  child.type_keys("N")
  wait_search_mark("match", "search")
end

graphical["reloading a hidden PDF preserves the reading position"] = function()
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("2G")
  wait_drawings(function()
    return child.lua_get("vim.w.iara_pdf_page") == " 2/3 "
  end)
  local pdf = child.api.nvim_get_current_buf()
  child.cmd("enew")
  helpers.write_file(file, "%PDF rebuilt fixture")
  wait_drawings(function(items)
    return #items == 0
      and child.lua_get("vim.api.nvim_buf_get_lines(..., 0, 3, false)", {
          pdf,
        })[3]
        == "Reading PDF…"
  end)
  child.api.nvim_win_set_buf(0, pdf)
  wait_drawings(function(items)
    return #items > 0 and child.lua_get("vim.w.iara_pdf_page") == " 2/3 "
  end)
end

graphical["text fallback drops graphical scroll keys"] = function()
  child.lua([[require("iara.features.pdf.graphics").virtual_scroll =
    function() return true end]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  eq(
    child.lua_get([[vim.fn.maparg("<C-d>", "n", false, true).desc]]),
    "Scroll PDF"
  )
  child.lua([[require("iara.features.pdf.graphics").available =
    function() return false end]])
  helpers.write_file(file, "%PDF rebuilt fixture")
  wait_page(1)
  eq(child.fn.maparg("<C-d>", "n"), "")
  child.type_keys("j")
  wait_page(2)
  child.type_keys("K")
  wait_page(1)
  child.type_keys("2J")
  wait_page(3)
end

local function fail_raster(page, failures)
  child.lua(
    [[
    local target, failures = ...
    local source = require("iara.features.pdf.source")
    local raster = source.raster
    _G.attempts = {}
    vim.env.IARA_TEST_PDF_PAGES = "30"
    vim.env.IARA_TEST_PDF_LANDSCAPE = "yes"
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return true end
    source.raster = function(path, page, prefix, size, done, format)
      if page == target then
        table.insert(_G.attempts, size)
        if #_G.attempts <= failures then
          vim.schedule(function() done(nil, "fixture render error") end)
          return { cancel = function() end }
        end
      end
      return raster(path, page, prefix, size, done, format)
    end
  ]],
    { page, failures }
  )
end

graphical["a failed slide retries at a smaller size"] = function()
  fail_raster(17, 1)
  open()
  wait_drawings(function(items)
    return #items > 0
  end)
  child.type_keys("17G")
  wait_drawings(function(items)
    return #items > 0 and items[1].path:find("page%-17%-")
  end)
  local attempts = child.lua_get("_G.attempts")
  eq(attempts[2], attempts[1] / 2)
  eq(child.lua_get("vim.w.iara_pdf_page"), " 17/30 ")
end

graphical["a failed slide can be retried when revisited"] = function()
  fail_raster(17, 2)
  open()
  wait_drawings(function(items)
    return #items > 0
  end)
  child.type_keys("16J")
  wait_drawings(function()
    return child.lua_get("vim.w.iara_pdf_page") == " 17/30 · Render failed "
  end)
  child.type_keys("J")
  wait_drawings(function(items)
    return #items > 0 and child.lua_get("vim.w.iara_pdf_page") == " 18/30 "
  end)
  child.type_keys("K")
  wait_drawings(function(items)
    return #items > 0 and items[1].path:find("page%-17%-")
  end)
  eq(child.lua_get("vim.w.iara_pdf_page"), " 17/30 ")
end

graphical["encoder recovery ignores stale callbacks"] = function()
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  local original = drawings()[1].path
  child.lua([[
    _G.failed_picture = next(_G.paint_controls)
    _G.report_fault = _G.paint_controls[_G.failed_picture].fault
    _G.report_fault("fixture encoder error")
  ]])
  wait_drawings(function(items)
    return #items == 1 and items[1].path ~= original
  end)
  local replacement = drawings()[1].path
  child.lua([[_G.report_fault("stale encoder error")]])
  eq(drawings()[1].path, replacement)
  eq(child.lua_get("vim.w.iara_pdf_page"), " 1/3 ")
end

graphical["encoder recovery preserves the other split"] = function()
  open()
  local original = child.api.nvim_get_current_win()
  child.cmd("vsplit")
  local split = child.api.nvim_get_current_win()
  wait_drawings(function(items)
    return #items == 2
  end)
  local base = drawings()[1].path
  child.lua(
    [[
      for _, control in pairs(_G.paint_controls) do
        if control.win == ... then
          control.fault("fixture encoder error")
          break
        end
      end
    ]],
    { split }
  )
  wait_drawings(function(items)
    local paths = {}
    for _, item in ipairs(items) do
      paths[item.win] = item.path
    end
    return paths[original] == base and paths[split] and paths[split] ~= base
  end)
end

graphical["a popup beside a PDF leaves its frame alone"] = function()
  open()
  local pdf = child.api.nvim_get_current_win()
  child.cmd("rightbelow vnew")
  wait_drawings(function(items)
    return #items == 1 and items[1].win == pdf
  end)
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    _G.invalidated = 0
    graphics.invalidate = function() _G.invalidated = _G.invalidated + 1 end
    _G.popup = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true),
      true, { relative = "win", win = 0, row = 1, col = 1,
        width = 12, height = 3 })
  ]])
  eq(#drawings(), 1)
  child.lua("vim.api.nvim_win_close(_G.popup, true)")
  child.type_keys("i", "test", "<Esc>")
  eq(child.fn.getline(1), "test")
  eq(#drawings(), 1)
  eq(child.lua_get("_G.invalidated"), 0)
end

graphical["page jumps target the originating PDF split"] = function()
  child.lua([[require("iara.features.pdf.graphics").virtual_scroll =
    function() return true end]])
  open()
  local origin = child.api.nvim_get_current_win()
  child.cmd("vsplit")
  local other = child.api.nvim_get_current_win()
  wait_drawings(function(items)
    return #items == 2
  end)
  child.api.nvim_set_current_win(origin)
  child.lua([[
    vim.ui.input = function(_, callback) _G.answer_page = callback end
  ]])
  child.type_keys("gp")
  child.api.nvim_set_current_win(other)
  child.lua([[_G.answer_page("3")]])
  wait_drawings(function()
    return child.lua_get("vim.w[...].iara_pdf_page", { origin }) == " 3/3 "
  end)
  eq(child.lua_get("vim.w.iara_pdf_page"), " 1/3 ")
  child.type_keys(":2<CR>")
  wait_drawings(function()
    return child.lua_get("vim.w.iara_pdf_page") == " 2/3 "
  end)
  eq(child.lua_get("vim.w[...].iara_pdf_page", { origin }), " 3/3 ")
end

local page_steps = MiniTest.new_set({ parametrize = { { false }, { true } } })
graphical["whole-page keys"] = page_steps

local function wait_page_start(page)
  wait_drawings(function()
    return child.lua_get(
      [[(function(page)
        if vim.w.iara_pdf_page ~= (" %d/3 "):format(page) then return false end
        for key, control in pairs(_G.paint_controls) do
          local read_top = _G.preview_tops[key]
          local top = read_top and read_top() or vim.fn.line("w0")
          if control.slot.row == top then return true end
        end
        return false
      end)(...)]],
      { page }
    )
  end)
end

page_steps["J and K jump to page starts and honor counts"] = function(virtual)
  child.lua(
    [[local virtual = ...
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return virtual end]],
    { virtual }
  )
  open()
  wait_page_start(1)
  child.type_keys("5j", "J")
  wait_page_start(2)
  child.type_keys("5j", "K")
  wait_page_start(1)
  child.type_keys("2J", "J")
  wait_page_start(3)
  child.type_keys("2K", "K")
  wait_page_start(1)
end

page_steps["bookmarks, jump history and position survive reopening"] = function(
  virtual
)
  child.lua(
    [[
    local virtual = ...
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return virtual end
  ]],
    { virtual }
  )
  open()
  wait_page_start(1)
  child.type_keys("J")
  wait_page_start(2)
  child.type_keys("ma", "G")
  wait_page_start(3)
  child.type_keys("<C-o>")
  wait_page_start(2)
  child.type_keys("<C-i>")
  wait_page_start(3)
  child.type_keys("q")
  open()
  wait_page_start(3)
  child.type_keys("'a")
  wait_page_start(2)
end

page_steps["thumbnail jumps and presentation restore the UI"] = function(
  virtual
)
  child.lua(
    [[
    local virtual = ...
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return virtual end
  ]],
    { virtual }
  )
  open()
  wait_page_start(1)
  local status, tabs = child.o.laststatus, child.o.showtabline
  child.type_keys("gt", "j", "<CR>")
  wait_page_start(2)
  child.type_keys("gP")
  eq(child.o.laststatus, 0)
  child.cmd("tabprevious")
  eq(child.o.laststatus, status)
  eq(child.o.showtabline, tabs)
  child.cmd("tabnext")
  eq(child.o.laststatus, 0)
  eq(child.o.showtabline, 0)
  child.type_keys("J")
  wait_page_start(3)
  child.type_keys("gP")
  eq(child.o.laststatus, status)
  eq(child.o.showtabline, tabs)
  wait_page_start(3)
end

page_steps["a cold turn first draws at window resolution"] = function(virtual)
  child.o.lines, child.o.columns = 112, 240
  child.lua(
    [[
    local virtual = ...
    local graphics = require("iara.features.pdf.graphics")
    graphics.virtual_scroll = function() return virtual end
    vim.env.IARA_TEST_PDF_PAGES = "12"
    local picture = graphics.picture
    graphics.picture = function(path, win, buf, rect)
      local size = vim.fs.basename(path):match("^page%-7%-(%d+)")
      if size and not _G.first_size then
        _G.first_size = tonumber(size)
        _G.screen_size = math.max(rect.width * 10, rect.height * 20)
      end
      return picture(path, win, buf, rect)
    end
  ]],
    { virtual }
  )
  open()
  wait_drawings(function(items)
    return #items > 0
  end)
  child.type_keys("6J")
  wait_drawings(function()
    return child.lua_get("vim.w.iara_pdf_page == ' 7/12 '")
  end)
  eq(child.lua_get("_G.screen_size > 1536"), true)
  eq(child.lua_get("_G.first_size >= _G.screen_size"), true)
end

graphical["Sixel stages a sharp run in the page turn direction"] = function()
  child.o.lines, child.o.columns = 112, 240
  child.lua([[
    vim.env.IARA_TEST_PDF_PAGES = "12"
    local graphics = require("iara.features.pdf.graphics")
    graphics.virtual_scroll = function() return true end
    _G.staged = {}
    graphics.warm = function(path, _, backward)
      local page, size = vim.fs.basename(path):match("^page%-(%d+)%-(%d+)")
      if not backward and tonumber(size) > 1536 then
        _G.staged[tonumber(page)] = true
      end
    end
  ]])
  open()
  wait_drawings(function()
    return child.lua_get("_G.staged[2] and _G.staged[3] and _G.staged[4]")
  end)
  child.type_keys("10J")
  wait_drawings(function()
    return child.lua_get("vim.w.iara_pdf_page == ' 11/12 '")
  end)
  child.type_keys("K")
  wait_drawings(function()
    return child.lua_get("_G.staged[9] and _G.staged[8] and _G.staged[7]")
  end)
end

graphical["K prepares the top of the preceding page"] = function()
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    graphics.virtual_scroll = function() return true end
    graphics.warm = function(path, _, backward)
      local page = vim.fs.basename(path):match("^page%-(%d+)%-")
      if vim.w.iara_pdf_page == " 2/3 " and page == "1" then
        _G.warmed_top = not backward
      end
    end
  ]])
  open()
  wait_page_start(1)
  child.type_keys("2J")
  wait_page_start(3)
  child.type_keys("K")
  wait_page_start(2)
  wait_drawings(function()
    return child.lua_get("_G.warmed_top == true")
  end)
end

graphical["repeated page keys wait for an uncached page"] = function()
  child.lua([[
    vim.env.IARA_TEST_PDF_STREAM_BATCH = "yes"
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return true end
  ]])
  open()
  wait_page_start(1)
  local dir = vim.fs.dirname(file)
  local renders = dir .. "/renders.log"
  eq(
    vim.wait(3000, function()
      return #vim.fn.readfile(renders) > 1
    end, 20),
    true
  )
  child.type_keys("JJJJJJ")
  helpers.write_file(dir .. "/release-2", "ready")
  wait_page_start(2)
  eq(vim.fn.readfile(renders), { "1 1", "2 3" })
  child.type_keys("JJJJJJ")
  helpers.write_file(dir .. "/release-3", "ready")
  wait_page_start(3)
end

graphical["repeated K waits for the renderer to draw the page"] = function()
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    graphics.page_drawn = function() return _G.drawn end
  ]])
  open()
  wait_page_start(1)
  child.type_keys("G")
  wait_page_start(3)
  child.type_keys("KKKKKK")
  wait_page_start(2)
  child.type_keys("KKKKKK")
  eq(child.lua_get("vim.w.iara_pdf_page"), " 2/3 ")
  child.lua("_G.drawn = true")
  child.type_keys("K")
  wait_page_start(1)
end

graphical["reuses page one and batches adjacent pages while idle"] = function()
  child.lua(
    [[
    local path = ...
    local cache = require("iara.features.pdf.raster_cache")
    local dir = require("iara.features.pdf.source").directory()
    local first = dir .. "/thumb.png"
    vim.fn.writefile({"cached"}, first)
    local key = cache.identity(path, "png")
    cache.release(cache.remember(key, dir, first, 2048, 7))
  ]],
    { file }
  )
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  eq(vim.fn.readfile(drawings()[1].path), { "cached" })
  local renders = vim.fs.dirname(file) .. "/renders.log"
  eq(
    vim.wait(3000, function()
      return vim.fn.filereadable(renders) == 1
    end, 20),
    true
  )
  eq(vim.fn.readfile(renders), { "2 3" })
  child.type_keys("q")
  helpers.write_file(file, "%PDF changed")
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  eq(vim.fn.readfile(drawings()[1].path), { "1" })
  eq(vim.fn.readfile(renders)[2], "1 1")
end

graphical["fits the raster to a smaller terminal viewport"] = function()
  child.o.lines = 24
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  eq(vim.fs.basename(drawings()[1].path):match("^page%-1%-(%d+)"), "768")
end

local function wait_counter(page, count)
  wait_drawings(function()
    return child.lua_get("vim.w.iara_pdf_page")
      == (" %d/%d "):format(page, count)
  end)
end

graphical["warms and retains both document ends for gg and G"] = function()
  child.lua([[
    vim.env.IARA_TEST_PDF_PAGES = "40"
    local graphics = require("iara.features.pdf.graphics")
    graphics.virtual_scroll = function() return true end
    graphics.warm = function(path)
      if vim.fs.basename(path):match("^page%-40%-") then
        _G.last_page_warm = true
      end
    end
  ]])
  open()
  wait_counter(1, 40)
  wait_drawings(function()
    return child.lua_get("_G.last_page_warm == true")
  end)
  for _, page in ipairs({ 8, 16, 24, 32 }) do
    child.type_keys(page .. "G")
    wait_counter(page, 40)
  end
  child.type_keys("G")
  wait_counter(40, 40)
  child.type_keys("gg")
  wait_counter(1, 40)
  local rendered = vim.fn.readfile(vim.fs.dirname(file) .. "/renders.log")
  local ends = vim.tbl_filter(function(line)
    return line == "1 1" or line == "40 40"
  end, rendered)
  eq(ends, { "1 1", "40 40" })
end

graphical["a visible page supersedes a running Poppler batch"] = function()
  child.lua([[vim.env.IARA_TEST_PDF_SLOW_BATCH = "yes"]])
  open()
  local renders = vim.fs.dirname(file) .. "/renders.log"
  eq(
    vim.wait(3000, function()
      return vim.fn.filereadable(renders) == 1 and #vim.fn.readfile(renders) > 1
    end, 20),
    true
  )
  eq(vim.fn.readfile(renders), { "1 1", "2 3" })
  child.type_keys("G")
  wait_drawings(function(items)
    for _, item in ipairs(items) do
      if vim.fs.basename(item.path):match("^page%-3%-") then
        return true
      end
    end
  end)
  eq(vim.fn.readfile(renders)[3], "3 3")
end

graphical["the visible page renders while a batch cancels"] = function()
  child.lua([[
      local source = require("iara.features.pdf.source")
      source.batch = function(_, _, _, _, _, _, done)
        _G.finish_batch = function() done({}) end
        return { cancel = function() _G.batch_cancelled = true end }
      end
    ]])
  open()
  eq(
    vim.wait(3000, function()
      return child.lua_get("_G.finish_batch ~= nil")
    end, 20),
    true
  )
  child.type_keys("G")
  wait_drawings(function(items)
    for _, item in ipairs(items) do
      if vim.fs.basename(item.path):match("^page%-3%-") then
        return true
      end
    end
  end)
  eq(child.lua_get("_G.batch_cancelled"), true)
  child.lua("_G.finish_batch()")
  eq(child.lua_get("vim.w.iara_pdf_page"), " 3/3 ")
end

graphical["Foot uses the next page before the batch finishes"] = function()
  child.lua([[
    vim.env.IARA_TEST_PDF_STREAM_BATCH = "yes"
    require("iara.features.pdf.graphics").virtual_scroll = function()
      return true
    end
  ]])
  open()
  local dir = vim.fs.dirname(file)
  local renders = dir .. "/renders.log"
  eq(
    vim.wait(3000, function()
      return vim.fn.filereadable(renders) == 1 and #vim.fn.readfile(renders) > 1
    end, 20),
    true
  )
  child.type_keys("]p")
  helpers.write_file(dir .. "/release-2", "ready")
  wait_drawings(function(items)
    for _, item in ipairs(items) do
      if vim.fs.basename(item.path):match("^page%-2%-") then
        return true
      end
    end
  end)
  eq(vim.fn.readfile(renders), { "1 1", "2 3" })
  eq(child.lua_get("vim.w.iara_pdf_page"), " 2/3 ")
  helpers.write_file(dir .. "/release-3", "ready")
end

local cold_scroll = MiniTest.new_set({ parametrize = { { true }, { false } } })
graphical["cold scroll"] = cold_scroll

cold_scroll["keeps the last complete viewport"] = function(virtual)
  child.lua(
    [[
    vim.env.IARA_TEST_PDF_STREAM_BATCH = "yes"
    local virtual = ...
    require("iara.features.pdf.graphics").virtual_scroll = function()
      return virtual
    end
  ]],
    { virtual }
  )
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  local function presented_top()
    return child.lua_get([[
      (function()
        local _, topline = next(_G.preview_tops)
        return topline and topline()
      end)()
    ]])
  end
  child.type_keys("2j")
  child.type_keys("3j")
  eq(#drawings(), 1)
  eq(presented_top(), 1)
  local dir = vim.fs.dirname(file)
  helpers.write_file(dir .. "/release-2", "ready")
  helpers.write_file(dir .. "/release-3", "ready")
  wait_drawings(function(items)
    return #items == 2 and presented_top() == 6
  end)
end

graphical["scrolling preloads pages before reaching them"] = function()
  child.lua([[
    vim.env.IARA_TEST_PDF_PAGES = "8"
    require("iara.features.pdf.graphics").virtual_scroll = function()
      return true
    end
  ]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  local dir = vim.fs.dirname(drawings()[1].path)
  eq(
    vim.wait(3000, function()
      return vim.fn.glob(dir .. "/page-4-*.ppm") ~= ""
    end, 10),
    true
  )
  child.type_keys("5j")
  local renders = vim.fs.dirname(file) .. "/renders.log"
  eq(
    vim.wait(3000, function()
      return vim.list_contains(vim.fn.readfile(renders), "5 5")
    end, 10),
    true
  )
  eq(vim.list_slice(vim.fn.readfile(renders), 1, 2), { "1 1", "2 4" })
end

graphical["scrolls across pages and reuses rasters"] = function()
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  local first = drawings()[1].path
  child.type_keys("5j")
  wait_drawings(function(items)
    return #items == 2
  end)
  eq(child.fn.line("w0"), 6)
  eq(child.lua_get("vim.w.iara_pdf_page"), " 1/3 ")
  eq(lines()[1]:match("%S"), nil)
  child.type_keys("]p")
  eq(child.lua_get("vim.w.iara_pdf_page"), " 2/3 ")
  eq(vim.fn.filereadable(first), 1)
  child.type_keys("q")
  eq(vim.fn.isdirectory(vim.fs.dirname(first)), 0)
end

graphical["keeps the scroll position when switching buffers"] = function()
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  local buf = child.api.nvim_get_current_buf()
  child.type_keys("5j")
  child.cmd("enew")
  wait_drawings(function(items)
    return #items == 0
  end)
  eq(child.api.nvim_buf_is_loaded(buf), true)
  child.cmd("buffer " .. buf)
  wait_drawings(function(items)
    return #items == 2
  end)
  eq(child.fn.line("w0"), 6)
end

graphical["overlapping floats leave both PDF pictures registered"] = function()
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.cmd("vsplit")
  wait_drawings(function(items)
    return #items == 2 and items[1].win ~= items[2].win
  end)
  for _, item in ipairs(drawings()) do
    local width = child.api.nvim_win_get_width(item.win)
    eq(item.rect.x, math.floor((width - item.rect.width) / 2))
  end
  local pdf_win = child.api.nvim_get_current_win()
  child.lua([[
    _G.overlay = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true),
      false, { relative = "editor", row = 1, col = 1, width = 20, height = 3 })
  ]])
  child.api.nvim_set_current_win(pdf_win)
  eq(#drawings(), 2)
  child.lua("vim.api.nvim_win_close(_G.overlay, true)")
  wait_drawings(function(items)
    return #items == 2
  end)
end

graphical["scrolling up warms the preceding page from the bottom"] = function()
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    graphics.virtual_scroll = function() return true end
    graphics.warm = function(path, _, backward)
      _G.warmed_path, _G.warmed_backward = vim.fs.basename(path), backward
    end
  ]])
  open()
  wait_drawings(function(items)
    return #items > 0
  end)
  child.type_keys("3+")
  child.type_keys("]p")
  wait_drawings(function()
    return child.lua_get([[vim.w.iara_pdf_page == " 2/3 "]])
  end)
  child.type_keys("8j")
  child.type_keys("k")
  wait_drawings(function()
    return child.lua_get([[
      _G.warmed_backward == true
        and _G.warmed_path:match("^page%-1%-") ~= nil
    ]])
  end)
end

graphical["Sixel scroll and zoom leave the editor grid still"] = function()
  child.lua([[
    require("iara.features.pdf.graphics").virtual_scroll = function()
      return true
    end
    _G.pdf_top = function()
      local _, read = next(_G.preview_tops)
      return read and read()
    end
  ]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  local width = drawings()[1].rect.width
  child.type_keys("4j")
  eq(
    vim.wait(1000, function()
      return child.lua_get("pdf_top()") == 5
    end, 10),
    true
  )
  eq(child.fn.line("w0"), 1)
  eq(child.api.nvim_buf_line_count(0), 1)
  child.type_keys("+")
  wait_drawings(function(items)
    return #items == 1 and items[1].rect.width > width
  end)
  eq(child.lua_get("pdf_top()"), 6)
  child.type_keys("0")
  wait_drawings(function(items)
    return #items >= 1 and items[1].rect.width == width
  end)
  eq(child.lua_get("pdf_top()"), 5)
  eq(child.fn.line("w0"), 1)
end

graphical["terminal scrollback skips PDF frames"] = function()
  open()
  wait_drawings(function(items)
    return #items > 0
  end)
  child.lua([[
    vim.cmd("vnew")
    _G.terminal_win = vim.api.nvim_get_current_win()
    _G.terminal_job = vim.fn.jobstart({ "cat" }, { term = true })
    vim.api.nvim_chan_send(_G.terminal_job, ("output\n"):rep(150))
    assert(vim.wait(2000, function()
      return vim.api.nvim_buf_line_count(0) >= 100
    end, 20))
  ]])
  child.cmd("normal! G")
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    _G.frames, _G.terminal_scrolls = 0, 0
    graphics.refresh = function() _G.frames = _G.frames + 1 end
    vim.api.nvim_create_autocmd("WinScrolled", {
      pattern = tostring(_G.terminal_win),
      callback = function() _G.terminal_scrolls = _G.terminal_scrolls + 1 end,
    })
  ]])
  child.cmd("normal! gg")
  wait_drawings(function()
    return child.lua_get("_G.terminal_scrolls > 0")
  end)
  eq(child.lua_get("_G.frames"), 0)
  child.lua("vim.cmd.wincmd('p')")
  child.lua("_G.frames = 0")
  child.type_keys("2j")
  wait_drawings(function()
    return child.lua_get("_G.frames > 0")
  end)
end

local function detail_path()
  for _, item in ipairs(drawings()) do
    if vim.fs.basename(item.path):match("^detail%-") then
      return item.path
    end
  end
end

local function check_lateral_crop(path)
  local before = drawings()[1].rect.raster_pixels
  child.type_keys("l")
  wait_drawings(function(items)
    local raster = items[1] and items[1].rect.raster_pixels
    return raster and raster.offset > before.offset
  end)
  eq(detail_path(), path)
end

graphical["large zoom reuses a native crop during a short scroll"] = function()
  child.o.lines = 45
  child.lua([[
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return true end
  ]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("99+")
  wait_drawings(detail_path)
  local first_crop = detail_path()
  child.type_keys("j")
  wait_drawings(function()
    return child.lua_get([[select(2, next(_G.preview_tops))() == 2]])
  end)
  eq(detail_path(), first_crop)
  check_lateral_crop(first_crop)
  child.type_keys("999h")
  wait_drawings(function()
    local path = detail_path()
    return path and path ~= first_crop
  end)
  eq(vim.fn.filereadable(first_crop), 1)
  local second_crop = detail_path()
  child.type_keys("0")
  wait_drawings(function()
    return #drawings() > 0 and not detail_path()
  end)
  eq(vim.fn.filereadable(second_crop), 1)
  child.type_keys("99+")
  wait_drawings(function()
    return detail_path() == first_crop
  end)
  child.type_keys("q")
  eq(vim.fn.filereadable(first_crop), 0)
  eq(vim.fn.filereadable(second_crop), 0)
end

local function second_page_row()
  return child.lua_get([[(function()
    local layout = require("iara.features.pdf.layout")
    local cols = vim.api.nvim_win_get_width(0)
    local rows = vim.api.nvim_win_get_height(0) - 3
    local info = { count = 3, ratios = {} }
    local pages = layout.arrange(info, cols, rows, 600, true)
    return pages[2].row
  end)()]])
end

graphical["high zoom warms the next page before settling there"] = function()
  child.o.lines = 45
  child.lua([[
    require("iara.features.pdf.graphics").virtual_scroll =
      function() return true end
  ]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("99+")
  wait_drawings(detail_path)
  local current = detail_path()
  local ahead = vim.fs.joinpath(vim.fs.dirname(current), "detail-2.ppm")
  local page_two = second_page_row()
  local near = page_two - child.api.nvim_win_get_height(0) - 3
  child.type_keys((near - 1) .. "j")
  eq(
    vim.wait(1000, function()
      return vim.fn.filereadable(ahead) == 1
    end, 10),
    true
  )
  eq(detail_path(), nil)
  child.type_keys((page_two - near) .. "j")
  wait_drawings(function()
    return detail_path() == ahead
  end)
end

graphical["high zoom prepares more of the same page during scroll"] = function()
  child.o.lines = 45
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    graphics.virtual_scroll = function() return true end
    graphics.warm_zoom = function(path)
      if vim.fs.basename(path):match("^detail%-") then
        _G.warmed_detail = path
      end
    end
    graphics.zoom_ready = function()
      _G.reused_while_moving = true
      return true
    end
  ]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("99+")
  wait_drawings(detail_path)
  local first = detail_path()
  child.type_keys("8j")
  wait_drawings(function()
    return child.lua_get("_G.warmed_detail ~= nil")
  end)
  eq(detail_path(), first)
  local next_crop = child.lua_get("_G.warmed_detail")
  child.type_keys("8j")
  wait_drawings(function()
    return detail_path() == next_crop
  end)
  eq(child.lua_get("_G.reused_while_moving"), true)
end

T["visible pages batch together and fall back on failure"] = function()
  local queue = require("iara.features.pdf.raster_queue")
  local view = { rasters = {}, prefetch_failed = {}, raster_recovery = {} }
  local call
  local work = {
    trim = function() end,
    step_upgrade = function() end,
    visible_size = function()
      return 768
    end,
    batch = function(_, first, last, size)
      call = { "batch", first, last, size }
    end,
    load = function(_, page, optional, size)
      call = { "page", page, optional, size }
    end,
  }
  local wanted = { [3] = true, [4] = true, [5] = true }
  queue.dispatch(view, { 3, 4, 5 }, wanted, 2, nil, work)
  eq(call, { "batch", 3, 4, 768 })
  view.prefetch_failed[3] = 768
  queue.dispatch(view, { 3, 4, 5 }, wanted, 2, nil, work)
  eq(call, { "page", 3, false, 768 })
end

T["retired PDF crops stay within the byte budget"] = function()
  local result = child.lua([[
    local source = require("iara.features.pdf.source")
    local detail = require("iara.features.pdf.detail")
    local dir = assert(source.directory())
    local state = detail.new("input.pdf", dir, function() end)
    source.crop = function(_, _, prefix, _, done)
      local path = prefix .. ".ppm"
      vim.fn.writefile({ "crop" }, path)
      vim.schedule(function() done(path, nil, 16 * 1024 * 1024) end)
      return { cancel = function() end }
    end
    local pane = {}
    local slot = { row = 1, width = 100, visible_width = 80, height = 400 }
    local screen = {
      top = 1, rows = 30, settled = true,
      cell = { cell_width = 10, cell_height = 20 },
    }
    for page = 1, 2 do
      detail.picture(state, pane, page, slot, screen)
      assert(vim.wait(500, function() return state.work == nil end, 5))
      detail.prune(state, pane)
    end
    local counts = {
      #state.cache, state.bytes, vim.fn.filereadable(dir .. "/detail-1.ppm"),
      vim.fn.filereadable(dir .. "/detail-2.ppm"),
    }
    detail.close(state, { pane })
    vim.fn.delete(dir, "rf")
    return counts
  ]])
  eq(result, { 1, 16 * 1024 * 1024, 0, 1 })
end

graphical["quick j and k pairs never accelerate"] = function()
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("jj")
  eq(child.fn.line("w0"), 3)
  child.lua([[
    vim.defer_fn(function() vim.api.nvim_input("j") end, 220)
  ]])
  wait_drawings(function()
    return child.fn.line("w0") == 4
  end)
  child.type_keys("j")
  eq(child.fn.line("w0"), 5)
  child.type_keys("kk")
  eq(child.fn.line("w0"), 3)
  child.lua([[
    vim.defer_fn(function() vim.api.nvim_input("k") end, 220)
  ]])
  wait_drawings(function()
    return child.fn.line("w0") == 2
  end)
  child.type_keys("k")
  eq(child.fn.line("w0"), 1)
  child.type_keys("3j")
  eq(child.fn.line("w0"), 4)
end

graphical["holding a PDF scroll key keeps the normal repeat step"] = function()
  child.lua([[
    require("iara.features.pdf.graphics").virtual_scroll = function()
      return true
    end
    _G.pdf_top = function()
      local _, read = next(_G.preview_tops)
      return read and read()
    end
  ]])
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("j")
  wait_drawings(function()
    return child.lua_get("pdf_top()") == 2
  end)
  child.lua([[
    vim.defer_fn(function() vim.api.nvim_input("jjjj") end, 350)
  ]])
  wait_drawings(function()
    return child.lua_get("pdf_top()") == 6
  end)
  child.type_keys("kk")
  wait_drawings(function()
    return child.lua_get("pdf_top()") == 4
  end)
end

graphical["early autorepeat stays at the normal PDF speed"] = function()
  open()
  wait_drawings(function(items)
    return #items == 1
  end)
  child.type_keys("j")
  eq(child.fn.line("w0"), 2)
  child.lua([[
    for i = 0, 3 do
      vim.defer_fn(function() vim.api.nvim_input("j") end, 70 + 30 * i)
    end
    vim.defer_fn(function() _G.repeat_complete = true end, 200)
  ]])
  wait_drawings(function()
    return child.lua_get("_G.repeat_complete == true")
  end)
  eq(child.fn.line("w0"), 6)
end

local function wait_frames(count)
  eq(
    vim.wait(1000, function()
      return child.lua_get("_G.frames") == count
    end, 10),
    true
  )
end

local function split_sizes()
  local widths = {}
  for _, drawing in ipairs(drawings()) do
    widths[drawing.win] = drawing.rect.width
  end
  return widths
end

graphical["PDF zoom and its limits belong to the focused split"] = function()
  child.lua([[require("iara.features.pdf.graphics").virtual_scroll =
    function() return true end]])
  open()
  child.cmd("rightbelow vsplit")
  child.cmd("aboveleft split")
  wait_drawings(function(items)
    return #items == 3
  end)
  local focus = child.api.nvim_get_current_win()
  local base = split_sizes()
  local other = next(base, focus) or next(base)
  child.type_keys("99+")
  wait_drawings(function(items)
    return #items >= 2 and split_sizes()[focus] > base[focus]
  end)
  local maximum = split_sizes()[focus]
  eq(maximum <= 6 * child.api.nvim_win_get_width(focus), true)
  eq(maximum > 3 * base[focus], true)
  for _, drawing in ipairs(drawings()) do
    local width = child.api.nvim_win_get_width(drawing.win)
    eq(drawing.rect.x + drawing.rect.visible <= width, true)
  end
  eq(split_sizes()[other], base[other])
  child.type_keys("99+")
  eq(split_sizes()[focus], maximum)
  child.api.nvim_set_current_win(other)
  child.type_keys("2-")
  wait_drawings(function(items)
    return #items >= 2 and split_sizes()[other] < base[other]
  end)
  eq(split_sizes()[focus], maximum)
  child.type_keys("0")
  wait_drawings(function(items)
    return #items >= 2 and split_sizes()[other] == base[other]
  end)
  eq(split_sizes()[focus], maximum)
end

local function drawing_in(win)
  for _, drawing in ipairs(drawings()) do
    if drawing.win == win then
      return drawing.rect
    end
  end
end

local function selection_controls()
  child.lua([[
    require("iara.features.pdf.graphics").virtual_scroll = function()
      return true
    end
    function _G.pdf_control()
      local win = vim.api.nvim_get_current_win()
      local first
      for _, control in pairs(_G.paint_controls) do
        if control.win == win and
            (not first or control.slot.row < first.slot.row) then
          first = control
        end
      end
      return first
    end
  ]])
  open()
  wait_drawings(function(items)
    return #items > 0
  end)
end

local function wait_marks(count)
  eq(
    vim.wait(5000, function()
      return child.lua_get(
        "pdf_control() and #(pdf_control().marks() or {}) == " .. count
      )
    end, 20),
    true
  )
end

graphical["Sixel keeps the document behind picker windows"] = function()
  selection_controls()
  local frame = drawings()
  child.lua([[
    _G.picker_windows = {}
    for _, col in ipairs({ 2, 22, 42 }) do
      local buf = vim.api.nvim_create_buf(false, true)
      local win = vim.api.nvim_open_win(buf, true, {
        relative = "editor", row = 2, col = col, width = 18, height = 5,
      })
      table.insert(_G.picker_windows, win)
    end
  ]])
  eq(drawings(), frame)
  child.lua([[
    for _, win in ipairs(_G.picker_windows) do
      vim.api.nvim_win_close(win, true)
    end
  ]])
  eq(drawings(), frame)
end

graphical["PDF selection follows lines and survives zoom"] = function()
  selection_controls()
  child.type_keys("v")
  wait_marks(2)
  child.type_keys("jl")
  wait_marks(3)
  local before = child.lua_get("pdf_control().marks()")
  eq(before[3].left, before[2].right)
  local width = child.lua_get("pdf_control().slot.width")
  child.type_keys("2+")
  wait_drawings(function()
    return child.lua_get("pdf_control().slot.width") > width
  end)
  eq(child.lua_get("pdf_control().marks()"), before)
  child.type_keys('"ay')
  wait_marks(0)
  eq(child.fn.getreg("a"), "First line\nSe")
end

local function wait_ai_popup()
  eq(
    vim.wait(5000, function()
      return child.lua_get("require('iara.extras.ai').current() ~= nil")
    end, 20),
    true
  )
end

graphical["PDF selection opens Ask AI without changing registers"] = function()
  child.lua([[
    vim.g.mapleader = " "
    require("iara.extras.ai").setup({ extras = { ai = true } })
    vim.fn.setreg('"', "previous text")
  ]])
  selection_controls()
  child.type_keys("v")
  wait_marks(2)
  child.type_keys("jl")
  wait_marks(3)
  local frame = drawings()
  child.type_keys(" ai")
  wait_ai_popup()
  eq(drawings(), frame)
  local payload =
    child.lua_get("require('iara.extras.ai').current().conversation.payload")
  eq(payload:find("sample 100%.PDF · page 1", 1, true) ~= nil, true)
  eq(payload:find("First line\nSe", 1, true) ~= nil, true)
  eq(
    child.lua_get("#require('iara.extras.ai').current().conversation.turns"),
    0
  )
  eq(child.fn.getreg('"'), "previous text")
end

graphical["Ask AI opens a general question on an unselected PDF"] = function()
  child.lua([[
    vim.g.mapleader = " "
    local ai = require("iara.extras.ai")
    ai.setup({ extras = { ai = true } })
  ]])
  selection_controls()
  child.type_keys(" ai")
  wait_ai_popup()
  eq(child.lua_get([[#require("iara.extras.ai").current().excerpt]]), 0)
end

local function mock_clipboard()
  child.lua([[
    vim.o.mouse = "a"
    vim.o.mousemodel = "popup_setpos"
    vim.g.clipboard = { name = "test", copy = { ["+"] = function(lines)
      _G.copied = table.concat(lines, "\n")
    end, ["*"] = function() end }, paste = { ["+"] = function()
      return { { _G.copied or "" }, "v" }
    end, ["*"] = function() return { { "" }, "v" } end }, cache_enabled = 0 }
  ]])
end

graphical["PDF right click offers Copy and Ask AI"] = function()
  mock_clipboard()
  child.lua([[require("iara.extras.ai").setup({ extras = { ai = true } })]])
  selection_controls()
  child.type_keys("v")
  wait_marks(2)
  child.type_keys("jl")
  wait_marks(3)
  child.api.nvim_input_mouse("right", "press", "", 0, 2, 6)
  eq(
    vim.wait(3000, function()
      return table.concat(lines(), "\n"):find("Copy text", 1, true) ~= nil
    end, 20),
    true
  )
  eq(lines(), { " 1  Copy text", " 2  Ask AI about selection" })
  local win = child.api.nvim_get_current_win()
  local config = child.api.nvim_win_get_config(win)
  child.api.nvim_input_mouse(
    "left",
    "press",
    "",
    0,
    config.row + 1,
    config.col + 3
  )
  eq(
    vim.wait(3000, function()
      return child.lua_get("_G.copied") == "First line\nSe"
    end, 20),
    true
  )
  wait_marks(0)
end

graphical["monochrome toggles in one PDF split at a time"] = function()
  selection_controls()
  local win = child.api.nvim_get_current_win()
  child.cmd("vsplit")
  wait_drawings(function(items)
    return #items == 2
  end)
  child.type_keys("<C-r>")
  eq(child.lua_get("pdf_control().monochrome()"), true)
  child.api.nvim_set_current_win(win)
  eq(child.lua_get("pdf_control().monochrome()"), vim.NIL)
  child.cmd("wincmd p")
  child.type_keys("<C-r>")
  eq(child.lua_get("pdf_control().monochrome()"), vim.NIL)
end

T["local Kitty reads just the packed RGB bytes of a P6 file"] = function()
  local path = helpers.temp_dir() .. "/page.ppm"
  local header = "P6\n12 2\n255\n"
  helpers.write_file(path, header .. ("x"):rep(72))
  local packet = child.lua(
    [[
    local graphics = require("iara.features.pdf.graphics")
    vim.env.KITTY_WINDOW_ID, vim.env.TERM = "3", "xterm-kitty"
    vim.env.SSH_TTY, vim.env.SSH_CONNECTION = nil, nil
    assert(graphics.local_rgb())
    local images = require("iara.features.pdf.kitty_images")
    local image, out = images.hold(...), {}
    assert(images.upload(image, out))
    images.release(image, out)
    vim.env.SSH_TTY = "/dev/pts/1"
    assert(not graphics.local_rgb())
    return out[1]
  ]],
    { path }
  )
  eq(packet:find("f=24,", 1, true) ~= nil, true)
  local fields = ("t=f,s=12,v=2,O=%d,S=72;"):format(#header)
  eq(packet:find(fields .. vim.base64.encode(path), 1, true) ~= nil, true)
end

local function kitty_png()
  local png = helpers.temp_dir() .. "/page.png"
  helpers.write_file(
    png,
    ("\0"):rep(12) .. "IHDR" .. string.char(0, 0, 0, 120, 0, 0, 0, 120)
  )
  return png
end

T["Kitty changes the placements around an overlapping window"] = function()
  local result = child.lua(
    [[
    local png = ...
    local frames = {}
    vim.api.nvim_ui_send = function(bytes) frames[#frames + 1] = bytes end
    local kitty = require("iara.features.pdf.kitty")
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_get_current_buf()
    local function measure()
      assert(vim.wait(2000, function() return #frames > 0 end))
      local frame = table.remove(frames, 1)
      return select(2, frame:gsub("a=p,", "")), frame
    end
    local picture = kitty.picture(png, win, buf,
      { x = 1, y = 0, width = 20, height = 9, preview = true })
    assert(not kitty.page_drawn(picture, 1))
    local first = measure()
    assert(kitty.page_drawn(picture, 1))
    local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true),
      false, { relative = "editor", row = 2, col = 4, width = 5, height = 3 })
    local partial, clipped = measure()
    vim.api.nvim_win_set_config(float, { hide = true })
    vim.cmd.redraw()
    local restored, final = measure()
    picture:clear()
    return { first, partial, restored, clipped:find("a=t,", 1, true) == nil,
      final:find("a=d,d=i", 1, true) ~= nil }
  ]],
    { kitty_png() }
  )
  eq(result, { 1, 4, 1, true, true })
end

T["Kitty reuses uploads and recovers after eviction"] = function()
  local result = child.lua(
    [[
      local api, png = vim.api, ...
      local frames = {}
      api.nvim_ui_send = function(bytes) frames[#frames + 1] = bytes end
      local kitty = require("iara.features.pdf.kitty")
      local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
      local rect = { x = 1, y = 0, width = 20, height = 9, preview = true }
      local function frame()
        assert(vim.wait(2000, function() return #frames > 0 end))
        return table.remove(frames, 1)
      end
      local first = kitty.picture(png, win, buf, rect)
      local sent = frame()
      local upload = "a=t,f=100,q=2,i="
      local image = assert(sent:match(upload .. "(%d+)"))
      first:clear()
      local second = kitty.picture(png, win, buf, rect)
      local reused = frame()
      local placement = assert(reused:match("a=p,[^;]+,i=" .. image ..
        ",p=(%d+)"))
      local reply = "\27_Gi=" .. image .. ",p=" .. placement
      api.nvim_exec_autocmds("TermResponse", { data = {
        sequence = reply .. ";ENOENT: absent",
      } })
      local recovered = frame()
      second:clear()
      return {
        reused:find(upload, 1, true) == nil,
        reused:find("a=d,d=i", 1, true) ~= nil,
        recovered:find(upload .. image, 1, true) ~= nil,
        recovered:match("a=p,[^;]+,i=" .. image .. ",p=(%d+)") == placement,
      }
    ]],
    { kitty_png() }
  )
  eq(result, { true, true, true, true })
end

T["selection reloads its visible marks after a cache eviction"] = function()
  local result = child.lua([[
    local source = require("iara.features.pdf.source")
    local lines = { { text = "Hi", x = {0, 0.5, 1}, top = 0, bottom = 0.5 } }
    source.text_layout = function(_, _, done)
      vim.schedule(function() done(lines) end)
      return { cancel = function() end }
    end
    local selected = require("iara.features.pdf.selection").new(
      "fixture.pdf", 12, function() end)
    for page = 1, 9 do
      selected:remember(page, lines)
      selected:place(page, 1, 1)
    end
    local evicted = selected:marks(1) == nil
    selected:visible(1, 1)
    local restored = vim.wait(2000, function() return selected:marks(1) end)
    return { evicted, restored }
  ]])
  eq(result, { true, true })
end

T["Sixel recolors follow the editor and terminal"] = function()
  child.lua([[
    local api = vim.api
    api.nvim_set_hl(0, "Normal", {})
    _G.osc = nil
    api.nvim_ui_send = function(bytes) _G.osc = bytes end
    local mono = require("iara.features.pdf.monochrome")
    _G.sample = { raster = { palette = "#0;2;0;0;0#1;2;100;100;100" } }
    _G.palette = function() return mono.frame(_G.sample).raster.palette end
    _G.report_colors = function(fg, bg)
      for code, color in pairs({ [10] = fg, [11] = bg }) do
        local sequence = ("\27]%d;rgb:%s\27\\"):format(code, color)
        api.nvim_exec_autocmds("TermResponse", {
          data = { sequence = sequence },
        })
      end
    end
    mono.query_terminal()
    _G.report_colors("dddd/bbbb/9999", "1717/1717/1717")
  ]])
  eq(child.lua_get("_G.osc"), "\27]11;?\27\\\27]10;?\27\\")
  eq(child.lua_get("_G.palette()"), "#0;2;87;73;60#1;2;9;9;9")
  child.lua([[_G.report_colors("11/22/33", "ee/ee/ee")]])
  eq(child.lua_get("_G.palette()"), "#0;2;7;13;20#1;2;93;93;93")
  child.lua(
    [[vim.api.nvim_set_hl(0, "Normal", { fg = "#ffffff", bg = "#000000" })]]
  )
  eq(child.lua_get("_G.palette()"), "#0;2;100;100;100#1;2;0;0;0")
end

local function drag_in_pdf()
  child.lua([[
    local control = pdf_control()
    local slot = control.slot
    local pos = vim.fn.win_screenpos(control.win)
    local width = vim.api.nvim_win_get_width(control.win)
    local left = math.floor((width - slot.visible_width) / 2)
    local original = vim.fn.getmousepos
    local function send(key, y, x)
      vim.fn.getmousepos = function()
        return { winid = control.win,
          screenrow = pos[1] + math.floor(slot.height * y),
          screencol = pos[2] + left + math.floor(slot.width * x)
            - (slot.offset or 0),
        }
      end
      assert(pdf_pointer(vim.keycode(key)) == "")
      vim.fn.getmousepos = original
    end
    send("<LeftMouse>", 0.14, 0.16)
    send("<LeftDrag>", 0.27, 0.218)
    send("<LeftRelease>", 0.27, 0.218)
  ]])
end

graphical["mouse drag selects text in the zoomed PDF pane"] = function()
  child.lua([[
    vim.on_key = function(callback)
      _G.pdf_pointer = callback
      return 1
    end
  ]])
  selection_controls()
  child.cmd("vsplit")
  wait_drawings(function(items)
    return #items == 2
  end)
  local win = child.api.nvim_get_current_win()
  child.type_keys("4+")
  wait_drawings(function()
    return drawing_in(win) and drawing_in(win).scrollbar
  end)
  child.type_keys("999h")
  wait_drawings(function()
    return drawing_in(win).offset == 0
  end)
  drag_in_pdf()
  wait_marks(3)
  child.type_keys('"ay')
  wait_marks(0)
  eq(child.fn.getreg("a"):match("^First line\nSe"), "First line\nSe")
end

graphical["the thumb tracks input while a crop finishes"] = function()
  child.lua([[require("iara.features.pdf.graphics").virtual_scroll =
    function() return true end]])
  open()
  local win = child.api.nvim_get_current_win()
  wait_drawings(function(items)
    return #items > 0
  end)
  child.type_keys("99+")
  wait_drawings(function()
    return drawing_in(win) and drawing_in(win).scrollbar
  end)
  local offset = drawing_in(win).offset
  child.lua([[require("iara.features.pdf.graphics").ready =
    function() return false end]])
  child.type_keys("999h")
  eq(
    vim.wait(1000, function()
      return child.lua_get([[select(2, next(_G.paint_controls)).bar().start]])
        == 0
    end, 10),
    true
  )
  eq(drawing_in(win).offset, offset)
  child.lua([[
    require("iara.features.pdf.graphics").ready = function() return true end
    select(2, next(_G.paint_controls)).ready()
  ]])
  wait_drawings(function()
    return drawing_in(win).offset == 0
  end)
end

local function mock_scrollbar_mouse()
  child.lua([[
    local graphics = require("iara.features.pdf.graphics")
    graphics.virtual_scroll = function() return true end
    vim.on_key = function(callback)
      _G.set_scrollbar = function(key, at_end)
        local win = vim.api.nvim_get_current_win()
        local controls = select(2, next(_G.paint_controls))
        local bar = controls.bar()
        local pos = vim.fn.win_screenpos(win)
        local offset = at_end and bar.width - 1 or bar.start
        local mouse = {
          winid = win,
          screenrow = pos[1] + vim.api.nvim_win_get_height(win) - 1,
          screencol = pos[2] + bar.x + offset,
        }
        local original = vim.fn.getmousepos
        vim.fn.getmousepos = function() return mouse end
        local ok, result = pcall(callback, vim.keycode(key))
        vim.fn.getmousepos = original
        assert(ok, result)
        assert(result == "")
      end
      return 1
    end
  ]])
end

graphical["releasing the scrollbar skips an obsolete crop"] = function()
  mock_scrollbar_mouse()
  open()
  local win = child.api.nvim_get_current_win()
  wait_drawings(function(items)
    return #items > 0
  end)
  child.type_keys("99+")
  wait_drawings(function()
    return drawing_in(win) and drawing_in(win).scrollbar
  end)
  local first = drawing_in(win)
  child.lua([[
    require("iara.features.pdf.graphics").ready = function() return false end
    set_scrollbar("<LeftMouse>")
    set_scrollbar("<LeftDrag>", true)
  ]])
  eq(drawing_in(win).offset, first.offset)
  child.lua([[set_scrollbar("<LeftRelease>", true)]])
  wait_drawings(function()
    return drawing_in(win).offset == first.width - first.visible
  end)
end

graphical["h and l pan only the zoomed split within page bounds"] = function()
  child.lua([[require("iara.features.pdf.graphics").virtual_scroll =
    function() return true end]])
  open()
  child.cmd("vsplit")
  wait_drawings(function(items)
    return #items == 2
  end)
  local win = child.api.nvim_get_current_win()
  child.type_keys("99+")
  wait_drawings(function()
    return drawing_in(win) and drawing_in(win).scrollbar
  end)
  local extended = drawing_in(win)
  eq(extended.offset > 0, true)
  child.type_keys("999h")
  wait_drawings(function()
    return drawing_in(win).offset == 0
  end)
  child.type_keys("999l")
  wait_drawings(function()
    return drawing_in(win).offset == extended.width - extended.visible
  end)
  for _, drawing in ipairs(drawings()) do
    if drawing.win ~= win then
      eq(drawing.rect.offset, 0)
      eq(drawing.rect.scrollbar, nil)
    end
  end
  child.type_keys("0")
  wait_drawings(function()
    return drawing_in(win) and not drawing_in(win).scrollbar
  end)
end

T["scrollbar drag keeps its grab point and clamps"] = function()
  local scrollbar = require("iara.features.pdf.scrollbar")
  local track = scrollbar.track({ width = 100, visible_width = 40 }, 42, 0.5)
  eq({ track.x, track.start, track.thumb }, { 1, 12, 16 })
  eq(scrollbar.offset(100, 40, 0.5), 30)
  local grab, held = scrollbar.drag_offset(track, 17)
  eq({ grab, held }, { 3, true })
  eq(scrollbar.position(track, 17, grab), 0.5)
  eq(scrollbar.position(track, -10, grab), 0)
  eq(scrollbar.position(track, 90, grab), 1)
  eq(scrollbar.track({ width = 40, visible_width = 40 }, 42), nil)
end

T["Sixel repairs preview damage outside its window redraw"] = function()
  child.lua([[
    package.loaded["iara.features.pdf.sixel_cache"] = {
      want = function() end, drop = function() end,
      hold = function() end, release = function() end,
      prepare = function(_, shape)
        local height = shape.height
        return { height = height, raster = {
          width = shape.width, height = height,
          palette = "#0;2;100;100;100",
          bands = vim.split(("#0~ "):rep(height / 6), " ", {
            trimempty = true,
          }),
        } }
      end,
    }
    package.loaded["image/utils/term"] = {
      get_size = function() return { cell_width = 10, cell_height = 18 } end,
    }
    _G.frames = 0
    vim.api.nvim_ui_send = function() _G.frames = _G.frames + 1 end
    vim.api.nvim_set_decoration_provider = function(_, provider)
      _G.provider = provider
    end
    _G.sixel = require("iara.features.pdf.sixel")
    local win = vim.api.nvim_get_current_win()
    _G.sixel.picture("fake", win, 1, {
      x = 1, y = 0, width = 4, height = 3, preview = true,
    })
  ]])
  eq(child.lua_get("_G.frames"), 1)
  child.lua("for _ = 1, 3 do _G.provider.on_end() end")
  eq(child.lua_get("_G.frames"), 1)
  wait_frames(2)
  child.lua([[
    _G.provider.on_win(nil, vim.api.nvim_get_current_win())
    _G.provider.on_end()
  ]])
  eq(child.lua_get("_G.frames"), 3)
end

local function mock_sixel_menu()
  child.lua([[
    local api = vim.api
    local raster = { width = 40, height = 18,
      palette = "#0;2;100;100;100", bands = { "#0!40~", "#0!40~", "#0!40~" } }
    package.loaded["iara.features.pdf.sixel_cache"] = {
      want = function() end, drop = function() end,
      hold = function() end, release = function() end,
      prepare = function() return { height = 18, raster = raster } end,
    }
    package.loaded["image/utils/term"] = {
      get_size = function() return { cell_width = 10, cell_height = 18 } end,
    }
    api.nvim_set_hl(0, "Normal", { fg = "#ffeecc", bg = "#171717" })
    api.nvim_ui_send = function(bytes)
      _G.frames = (_G.frames or 0) + 1
      _G.last_frame = bytes
    end
    api.nvim_set_decoration_provider = function(_, provider)
      _G.provider = provider
    end
    _G.sixel = require("iara.features.pdf.sixel")
    _G.sixel.picture("page", api.nvim_get_current_win(), 1, {
      x = 1, y = 0, width = 4, height = 1,
      monochrome = function() return _G.mono end,
    })
    _G.show_menu = function()
      local buf = api.nvim_create_buf(false, true)
      _G.menu = api.nvim_open_win(buf, false, { relative = "editor",
        row = 1, col = 1, width = 8, height = 1, focusable = false,
        noautocmd = true, style = "minimal" })
      _G.provider.on_win(nil, _G.menu)
      _G.provider.on_end()
    end
    _G.hide_menu = function()
      api.nvim_win_close(_G.menu, true)
      _G.provider.on_end()
    end
  ]])
end

T["moving a float repaints the exposed width of a Sixel page"] = function()
  mock_sixel_menu()
  wait_frames(1)
  child.lua("_G.show_menu()")
  child.lua([[
    vim.api.nvim_win_set_config(_G.menu, {
      relative = "editor", row = 1, col = 3,
    })
    _G.provider.on_win(nil, _G.menu)
    _G.provider.on_end()
  ]])
  wait_frames(2)
  local bytes = child.lua_get("_G.last_frame")
  eq(bytes:find('\27[2;2H\27P0;1;0q"1;1;20;18', 1, true) ~= nil, true)
  eq(bytes:find("#0!20~", 1, true) ~= nil, true)
  eq(bytes:find("!40~", 1, true), nil)
end

T["Sixel restores the PDF after a non-focusable menu closes"] = function()
  mock_sixel_menu()
  wait_frames(1)
  for _, mono in ipairs({ false, true }) do
    child.lua("_G.mono = ...; _G.sixel.refresh()", { mono })
    local frames = child.lua_get("_G.frames")
    local palette = mono and "#0;2;9;9;9" or "#0;2;100;100;100"
    child.lua("_G.show_menu()")
    eq(child.lua_get("_G.frames"), frames)
    child.lua("_G.hide_menu()")
    wait_frames(frames + 1)
    eq(child.lua_get("_G.last_frame"):find(palette, 1, true) ~= nil, true)
  end
end

local function mock_pending_sixel_frame()
  child.lua([[
    local win = vim.api.nvim_get_current_win()
    local raster = { width = 40, height = 18,
      palette = "#0;2;100;100;100", bands = { "#0~", "#0~", "#0~" } }
    local waiting, complete = { height = 18 }, { height = 18, raster = raster }
    package.loaded["iara.features.pdf.sixel_cache"] = {
      want = function() end, drop = function() end,
      hold = function() end, release = function() end,
      prepare = function(path, _, ready)
        if path == "pending" then
          _G.complete = function()
            waiting.raster = raster
            ready()
          end
          return waiting
        end
        return complete
      end,
    }
    package.loaded["image/utils/term"] = {
      get_size = function() return { cell_width = 10, cell_height = 18 } end,
    }
    vim.api.nvim_ui_send = function() _G.frames = (_G.frames or 0) + 1 end
    vim.api.nvim_set_decoration_provider = function() end
    local sixel = require("iara.features.pdf.sixel")
    _G.page_drawn = function() return sixel.page_drawn(win, 2) end
    local function picture(path, y, top)
      local rect = { x = 1, y = y, width = 4, height = 1,
        topline = function() return top end }
      return sixel.picture(path, win, 1, rect)
    end
    local before = picture("before", 0, 1)
    vim.schedule(function()
      before.clear()
      picture("ready", 0, 2)
      picture("pending", 2, 2)
    end)
  ]])
end

T["Sixel keeps the frame while the next page is pending"] = function()
  mock_pending_sixel_frame()
  eq(child.lua_get("_G.frames"), 1)
  eq(child.lua_get("_G.page_drawn()"), false)
  child.lua("_G.complete()")
  eq(child.lua_get("_G.frames"), 2)
  eq(child.lua_get("_G.page_drawn()"), true)
end

local function mock_pending_replacement()
  child.lua([[
    local api = vim.api
    local win = api.nvim_get_current_win()
    local bands = vim.fn['repeat']({ '#0!40~' }, 3)
    local frame = {
      height = 18, raster = { width = 40, height = 18,
        palette = '#0;2;100;100;100', bands = bands },
    }
    package.loaded['iara.features.pdf.sixel_cache'] = {
      want = function() end, drop = function() end,
      hold = function() end, release = function() end,
      prepare = function(path)
        return path == 'pending' and { height = 18 } or frame
      end,
    }
    package.loaded['image/utils/term'] = {
      get_size = function() return { cell_width = 10, cell_height = 18 } end,
    }
    api.nvim_ui_send = function(bytes) _G.last_frame = bytes end
    api.nvim_set_decoration_provider = function() end
    local sixel = require('iara.features.pdf.sixel')
    local rect = { x = 1, y = 0, width = 4, height = 1 }
    local previous = sixel.picture('previous', win, 1, rect)
    local buf = api.nvim_create_buf(false, true)
    local preview = api.nvim_open_win(buf, false, { relative = 'editor',
      row = 4, col = 55, width = 12, height = 4, style = 'minimal' })
    local thumb = sixel.picture('preview', preview, buf,
      vim.tbl_extend('force', rect, { preview = true }))
    _G.dismiss_preview = function()
      _G.last_frame = nil
      previous.clear()
      sixel.picture('pending', win, 1, rect)
      thumb.clear()
      api.nvim_win_close(preview, true)
    end
  ]])
end

T["closing a preview restores the document during a render"] = function()
  mock_pending_replacement()
  child.lua("_G.dismiss_preview()")
  local bytes = child.lua_get("_G.last_frame")
  eq(type(bytes), "string")
  eq(bytes:find('\27[2;2H\27P0;1;0q"1;1;40;18', 1, true) ~= nil, true)
end

T["Sixel clears the terminal grid before painting after a split"] = function()
  child.lua([[
    local api = vim.api
    package.loaded["iara.features.pdf.sixel_cache"] = {
      want = function() end, drop = function() end,
      hold = function() end, release = function() end,
      prepare = function()
        return { height = 18, raster = { width = 40, height = 18,
          palette = "#0;2;100;100;100", bands = { "#0~", "#0~", "#0~" } } }
      end,
    }
    package.loaded["image/utils/term"] = {
      get_size = function() return { cell_width = 10, cell_height = 18 } end,
    }
    _G.output = {}
    local normal = vim.cmd.normal
    vim.cmd.normal = function(opts)
      table.insert(_G.output, opts.args[1])
      normal(opts)
    end
    api.nvim_ui_send = function(bytes) table.insert(_G.output, bytes) end
    api.nvim_set_decoration_provider = function() end
    _G.sixel = require("iara.features.pdf.sixel")
    _G.sixel.picture("fake", api.nvim_get_current_win(), 1, {
      x = 1, y = 0, width = 4, height = 1,
    })
  ]])
  child.lua([[
    _G.output = {}
    vim.cmd.vsplit()
    _G.sixel.refresh()
  ]])
  local events = child.lua_get("_G.output")
  eq(#events, 2)
  eq(events[1], "\12")
  eq(events[2]:find("\27P0;1;0q", 1, true) ~= nil, true)
end

local function prepare_sixel_sources(dir)
  child.lua(
    [[
    local dir = ...
    local cache = require("iara.features.pdf.sixel_cache")
    local function picture(name, first_pixel)
      local path = dir .. "/" .. name .. ".ppm"
      local f = assert(io.open(path, "wb"))
      f:write("P6\n2 1\n255\n", first_pixel, "\255\255\255")
      f:close()
      local shape = { width = 2, height = 6, page_width = 2 }
      return cache.warm(path, shape, 1, function() end)
    end
    _G.gray = picture("gray", "\0\0\0")
    _G.color = picture("color", "\255\0\0")
  ]],
    { dir }
  )
end

T["Sixel encodes grayscale and reuses color detection"] = function()
  prepare_sixel_sources(vim.fs.dirname(file))
  eq(
    vim.wait(5000, function()
      return child.lua_get("_G.gray.raster ~= nil and _G.color.raster ~= nil")
    end, 20),
    true
  )
  eq(child.lua_get("_G.gray.raster.bands"), { "#63!2~$#0~" })
  eq(child.lua_get("_G.color.raster.bands"), { "#0!2~$#2~" })
  child.lua([[
    local cache = require("iara.features.pdf.sixel_cache")
    local shape = { width = 3, height = 6, page_width = 3 }
    _G.second_crop = cache.warm(_G.color.path, shape, 1, function() end)
  ]])
  eq(
    vim.wait(5000, function()
      return child.lua_get("_G.second_crop.raster ~= nil")
    end, 20),
    true
  )
  eq(child.lua_get("_G.second_crop.gray"), false)
  eq(child.lua_get("_G.second_crop.colors == _G.color.colors"), true)
end

T["a failed Sixel warmup can still render visible bands"] = function()
  local result = child.lua([[
    local cache = require("iara.features.pdf.sixel_cache")
    local encoder = require("iara.features.pdf.sixel_encode")
    local calls = {}
    encoder.start = function(entry, task, done)
      table.insert(calls, task.priority)
      if task.priority > 0 then
        return done({ width = entry.width, height = entry.height,
          palette = "#0;2;100;100;100", opaque = true, bands = { "#0!2~" } })
      end
      done()
    end
    local shape = { width = 2, height = 6, page_width = 2 }
    local entry = cache.warm("slide.ppm", shape, 1)
    assert(vim.wait(1000, function() return #calls == 1 end))
    cache.prepare("slide.ppm", shape)
    cache.want(entry, {}, 1, 1, true)
    assert(vim.wait(1000, function() return entry.raster ~= nil end))
    return { calls, entry.raster.bands }
  ]])
  eq(result, { { 0, 2 }, { "#0!2~" } })
end

local SCROLL_COMPOSITOR = [[
    local cell_height, highlight, split, opaque = ...
    local api = vim.api
    local raster = { width = 40, height = 720, palette = "#0;2;100;100;100",
      opaque = opaque,
      bands = vim.split(("#0!40~ "):rep(120), " ", { trimempty = true }) }
    if split then
      for i = 22, 25 do
        raster.bands[i] = "#0!40~$#1!30?!10~"
      end
      vim.cmd("vnew")
    end
    package.loaded["iara.features.pdf.sixel_cache"] = {
      want = function() end, drop = function() end,
      hold = function() end, release = function() end,
      prepare = function()
        return { height = raster.height, raster = raster }
      end,
    }
    package.loaded["image/utils/term"] = {
      get_size = function()
        return { cell_width = 10, cell_height = cell_height }
      end,
    }
    api.nvim_set_decoration_provider = function() end
    api.nvim_ui_send = function(bytes) _G.last_frame = bytes end
    local sixel = require("iara.features.pdf.sixel")
    local top = 2
    _G.shift_pdf = function(delta)
      top, _G.last_frame = top + delta, ""
      sixel.refresh()
    end
    local win = api.nvim_get_current_win()
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].foldcolumn = "0"
    local marks = {
      { left = 0.1, right = 0.8, top = 0.75, bottom = 0.81, kind = "match" },
    }
    sixel.picture("fake", win, api.nvim_get_current_buf(), {
      x = 1, y = 0, width = 4, height = 40,
      topline = function() return top end,
      selection = highlight and function() return marks end or nil,
      selection_slot = { width = 4, height = 40 },
    })
]]

local function mock_scroll_compositor(cell_height, highlight, split, opaque)
  child.lua(
    SCROLL_COMPOSITOR,
    { cell_height or 18, highlight or false, split or false, opaque or false }
  )
end

local function sent(fragment)
  return child.lua(
    "local text = ...; return _G.last_frame:find(text, 1, true) ~= nil",
    { fragment }
  )
end

T["Sixel sends only the edge when the old rows match"] = function()
  mock_scroll_compositor()
  child.lua("_G.shift_pdf(2)")
  local height = child.api.nvim_win_get_height(0)
  local erase = ("\27[1;1;2;%d$z"):format(child.o.columns)
  eq(sent(erase .. ("\27[1;%dr\27[2S\27[r"):format(height)), true)
  eq(sent('q"1;1;40;36'), true)
  child.lua("_G.shift_pdf(-2)")
  eq(sent("\27[2T\27[r"), true)
  eq(sent('q"1;1;40;36'), true)
end

T["Sixel paints search marks in newly exposed rows"] = function()
  mock_scroll_compositor(18, true)
  child.lua("_G.shift_pdf(10)")
  eq(sent("\27[10S\27[r"), true)
  -- The entering portion of the result has the active match palette.
  eq(sent("#0;2;100;85;73"), true)
end

T["Sixel reuses pixels on repeated one-row scrolls at 31 px"] = function()
  mock_scroll_compositor(31)
  for _ = 1, 8 do
    child.lua("_G.shift_pdf(1)")
    eq(sent("\27[1S\27[r"), true)
    child.lua("_G.shift_pdf(0)")
  end
  child.lua("_G.shift_pdf(-1)")
  eq(sent("\27[1T\27[r"), true)
  eq(sent("\27P0;1;0q"), true)
end

T["Sixel trims a partial band before the retained scroll rows"] = function()
  mock_scroll_compositor(33, false, false, true)
  eq(sent("\27P0;0;0q"), true)
  child.lua("_G.shift_pdf(1)")
  child.lua("_G.shift_pdf(-1)")
  eq(sent("\27[1T\27[r"), true)
  eq(sent('\27[1;2H\27P0;1;0q"1;1;40;33'), true)
end

T["Sixel sends a smaller aligned strip during downward scrolling"] = function()
  local data = require("iara.features.pdf.sixel_data")
  local scroll = require("iara.features.pdf.sixel_scroll")
  local raster = {
    width = 40,
    height = 1200,
    palette = "#0;2;100;100;100",
    bands = vim.split(("#0!40~ "):rep(200), " ", { trimempty = true }),
  }
  local function region(skip)
    local first, last = data.bounds(raster.height, skip, 560)
    local slice = {
      row = 1,
      col = 2,
      rows = 20,
      cols = 4,
      height = 560,
      cell = 28,
      skip = skip,
      frame = assert(data.capture(raster, first, last)),
    }
    return {
      row = 1,
      height = 20,
      width = 80,
      document = skip / 28 + 1,
      slices = { slice },
    }
  end
  local before, after = region(0), region(224)
  local update = assert(scroll.update(before, after))
  local slice = after.slices[1]
  local exact = assert(data.pack_rows(slice.frame, 532, 252))
  local aligned = assert(data.pack_rows(slice.frame, 504, 280))
  eq(#aligned < #exact, true)
  eq(update:find("\27[11;2H" .. aligned, 1, true) ~= nil, true)
end

T["Sixel repacks exact rows across a color band boundary"] = function()
  local data = require("iara.features.pdf.sixel_data")
  local raster = {
    width = 2,
    height = 12,
    opaque = true,
    palette = "#1;2;100;0;0#2;2;0;0;100",
    bands = { "#1!2~", "#2!2~" },
  }
  local frame = assert(data.capture(raster, 1, 2))
  eq(
    data.pack_rows(frame, 4, 5),
    '\27P0;1;0q"1;1;2;5#1;2;100;0;0#2;2;0;0;100#1!2B$#2!2[\27\\'
  )
  eq(
    data.pack_rows(frame, 0, 2),
    '\27P0;1;0q"1;1;2;2#1;2;100;0;0#2;2;0;0;100#1!2B\27\\'
  )
  eq(data.pack_rows(frame, 0, 12), (data.pack(frame, 1, 2)))
  local fragment = assert(data.fragment(frame, 4, 5, 0, 1))
  eq(data.pack(fragment, 1, 1):sub(1, 9), '\27P0;1;0q"')
  eq(data.pack_rows(frame, 9, 4), nil)
end

T["Sixel can shift bands larger than its reusable buffer"] = function()
  local data = require("iara.features.pdf.sixel_data")
  local palette = "#1;2;100;100;100"
  local plane = "$#1" .. ("~KFD"):rep(768)
  local raster = { width = 3072, palette = palette, bands = { plane:rep(24) } }
  local frame = assert(data.capture(raster, 1, 1))
  local clipped = "$#1" .. ("B?B@"):rep(768)
  local expected = '\27P0;1;0q"1;1;3072;2' .. palette .. clipped:rep(24)
  eq(data.pack_rows(frame, 0, 2), expected .. "\27\\")
end

T["Sixel leaves overlays and side-by-side splits in place"] = function()
  mock_scroll_compositor()
  child.lua([[
    _G.float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true),
      false, { relative = "editor", row = 1, col = 1, width = 5, height = 3,
        focusable = false })
    _G.shift_pdf(2)
  ]])
  eq(sent("\27[2S\27[r"), false)
  child.lua([[
    vim.api.nvim_win_close(_G.float, true)
    vim.cmd.vsplit()
    _G.shift_pdf(2)
  ]])
  eq(sent("\27[2S\27[r"), false)
  eq(sent("\27P0;1;0q"), true)
end

T["Sixel scroll repaints only changed rows next to another window"] = function()
  mock_scroll_compositor(31, false, true)
  local initial = child.lua_get("#_G.last_frame")
  child.lua("_G.shift_pdf(1)")
  eq(sent("\27[1S\27[r"), false)
  eq(sent("\27[4;2;5;5$z"), true)
  eq(sent('q"1;1;40;62'), true)
  eq(child.lua_get("#_G.last_frame") < initial / 2, true)
  child.lua("_G.shift_pdf(-1)")
  eq(sent("\27[4;2;5;5$z"), true)
end

T["Opaque Sixel replaces an equal-sized window slice directly"] = function()
  mock_scroll_compositor(18, true, true, true)
  child.lua("_G.shift_pdf(1)")
  eq(sent("\27P0;0;0q"), true)
  eq(sent("$z"), false)
end

T["Sixel enlarges the page and encodes only the center columns"] = function()
  local path = file .. ".ppm"
  local ppm = assert(io.open(path, "wb"))
  local black, white = "\0\0\0", "\255\255\255"
  ppm:write("P6\n4 1\n255\n", black, white, black, black)
  ppm:close()

  local render = require("iara.features.pdf.sixel_ppm")
  local bands = render(path, 2, 6, 4)
  eq(bands, "#63!2~$#0?~")
  eq((render(path, 2, 6, 4, 1, 1, true, 0)), "#63!2~$#0~")
  eq((render(path, 2, 6, 4, 1, 1, true, 2)), "#63!2~$#0~~")
end

local function rgb_bin(bin)
  return math.floor(bin / 1024), math.floor(bin / 32) % 32, bin % 32
end

T["Sixel palette lookup picks the nearest color with stable ties"] = function()
  local ffi = require("ffi")
  local codec = require("iara.features.pdf.sixel_palette")
  local pixels =
    string.char(17, 30, 220, 48, 120, 99, 210, 135, 40, 80, 25, 128)
  local lookup = codec.build(ffi.cast("const uint8_t*", pixels), #pixels)
  local seeds = {}
  for offset = 32769, #lookup, 3 do
    local seed = codec.index(lookup:byte(offset, offset + 2))
    seeds[seed] = (offset - 32769) / 3
  end
  local order = vim.tbl_keys(seeds)
  table.sort(order)
  local expected = {}
  for bin = 0, 32767 do
    local r, g, b = rgb_bin(bin)
    local best, nearest = math.huge, nil
    for _, seed in ipairs(order) do
      local pr, pg, pb = rgb_bin(seed)
      local distance = 2 * (r - pr) ^ 2 + 3 * (g - pg) ^ 2 + (b - pb) ^ 2
      if distance < best then
        best, nearest = distance, seeds[seed]
      end
    end
    expected[#expected + 1] = string.char(nearest)
  end
  eq(lookup:sub(1, 32768) == table.concat(expected), true)
end

T["Sixel refreshes the color palette for a sharper source"] = function()
  local dir = vim.fs.dirname(file)
  local low, high = dir .. "/low.ppm", dir .. "/high.ppm"
  local function write(path, pixel)
    local ppm = assert(io.open(path, "wb"))
    ppm:write("P6\n2 12\n255\n", pixel:rep(24))
    ppm:close()
  end
  write(low, "\127\127\127")
  write(high, "\255\0\0")
  eq(
    child.lua(
      [[
      local low, high = ...
      local cache = require("iara.features.pdf.sixel_cache")
      local shape = { width = 2, height = 12, page_width = 2 }
      local original = cache.warm(low, shape, 1, function() end)
      assert(vim.wait(2000, function() return original.raster ~= nil end))
      assert(original.gray)
      cache.retain(low, high, 12)
      local updated = cache.prepare(high, shape)
      assert(updated.raster == original.raster)
      cache.want(updated, "viewport", 1, 2, true)
      assert(vim.wait(2000, function() return cache.ready(high, shape) end))
      return updated.gray == false
        and updated.raster.palette ~= original.raster.palette
      ]],
      { low, high }
    ),
    true
  )
end

T["Sixel starts the current zoom while two superseded jobs drain"] = function()
  child.lua([[
    _G.jobs = {}
    package.loaded["iara.features.pdf.sixel_encode"] = {
      start = function(entry, task)
        _G.jobs[#_G.jobs + 1] = { entry.path, task.first, task.last }
      end,
    }
    local cache = require("iara.features.pdf.sixel_cache")
    _G.cache = cache
    _G.request = function(path)
      local shape = { width = 720, height = 2400, page_width = 720 }
      local entry = cache.prepare(path, shape, function() end)
      cache.want(entry, path, 150, 240, true)
    end
    _G.request("old-a")
    _G.request("old-b")
  ]])
  eq(child.lua_get("#_G.jobs"), 2)
  child.lua([[
    _G.cache.forget("old-a")
    _G.cache.forget("old-b")
    _G.request("current")
  ]])
  eq(child.lua_get("_G.jobs[3]"), { "current", 150, 240 })
end

T["Sixel reserves the third worker for the focused viewport"] = function()
  child.lua([[
    _G.jobs = {}
    package.loaded["iara.features.pdf.sixel_encode"] = {
      start = function(entry) table.insert(_G.jobs, entry.path) end,
    }
    local cache = require("iara.features.pdf.sixel_cache")
    local shape = { width = 720, height = 2400, page_width = 720 }
    _G.request_bands = function(path, focused)
      local entry = cache.prepare(path, shape, function() end)
      cache.want(entry, path, 150, 240, focused)
    end
    _G.request_bands("side", false)
    cache.stage("next", shape, 1, 40)
  ]])
  eq(child.lua_get("_G.jobs"), { "side", "next" })
  child.lua('_G.request_bands("other", false)')
  eq(child.lua_get("_G.jobs"), { "side", "next" })
  child.lua('_G.request_bands("focused", true)')
  eq(child.lua_get("_G.jobs"), { "side", "next", "focused" })
end

T["Sixel can warm the opposite edge of a previously staged page"] = function()
  child.lua([[
    _G.jobs = {}
    package.loaded["iara.features.pdf.sixel_encode"] = {
      start = function(_, task, done)
        _G.jobs[#_G.jobs + 1] = { task.first, task.last }
        _G.finish_old = done
      end,
    }
    local cache = require("iara.features.pdf.sixel_cache")
    local shape = { width = 720, height = 2400, page_width = 720 }
    local entry = cache.stage("page", shape, 1, 40)
    _G.warm_bottom = function()
      assert(cache.stage("page", shape, 360, 400) == entry)
      _G.finish_old()
    end
  ]])
  eq(child.lua_get("_G.jobs"), { { 1, 40 } })
  child.lua("_G.warm_bottom()")
  eq(child.lua_get("_G.jobs"), { { 1, 40 }, { 360, 400 } })
end

T["Sixel keeps an in-flight encode ahead of a moving viewport"] = function()
  child.lua([[
    _G.jobs = {}
    package.loaded["iara.features.pdf.sixel_encode"] = {
      start = function(_, task) table.insert(_G.jobs, task) end,
    }
    local cache = require("iara.features.pdf.sixel_cache")
    local shape = { width = 720, height = 1200, page_width = 720 }
    local entry = cache.prepare("scroll", shape, function() end)
    entry.raster = { bands = vim.split(("band "):rep(40), " ") }
    entry.raster.bands[41] = nil
    _G.visible_bands = function(first, last)
      cache.want(entry, "viewport", first, last, true)
    end
    _G.visible_bands(1, 40)
  ]])
  eq(child.lua_get("{_G.jobs[1].first, _G.jobs[1].last}"), { 41, 64 })
  child.lua("_G.visible_bands(9, 40)")
  eq(child.lua_get("{#_G.jobs, _G.jobs[1].cancelled == true}"), { 1, false })
  child.lua("_G.visible_bands(25, 50)")
  eq(child.lua_get("_G.jobs[1].priority"), 2)
  child.lua("_G.visible_bands(130, 169)")
  eq(child.lua_get("_G.jobs[1].cancelled"), true)
  eq(child.lua_get("{_G.jobs[2].first, _G.jobs[2].last}"), { 130, 169 })
end

T["partial Sixel bands match the same portion of a whole page"] = function()
  local path = file .. ".ppm"
  local ppm = assert(io.open(path, "wb"))
  ppm:write("P6\n1 24\n255\n")
  for row = 0, 23 do
    ppm:write(string.char(row * 11):rep(3))
  end
  ppm:close()
  local render = require("iara.features.pdf.sixel_ppm")
  local full = vim.split(assert(render(path, 4, 60, 4)), "-", { plain = true })
  local partial = render(path, 4, 60, 4, 4, 7, true)
  eq(partial, table.concat(full, "-", 4, 7))
end

T["Sixel preserves ink at the edge of a skipped paper block"] = function()
  local path = file .. ".ppm"
  local ppm = assert(io.open(path, "wb"))
  local white = "\255\255\255"
  local row = white:rep(48) .. "\0\0\0" .. white:rep(143)
  ppm:write("P6\n192 6\n255\n", row:rep(6))
  ppm:close()
  local render = require("iara.features.pdf.sixel_ppm")
  eq((render(path, 192, 6, 192)), "#63!192~$#0!48?~")
  eq((render(path, 384, 6, 384)), "#63!384~$#16!96?~~$#47!95?~??~")
end

T["Sixel splits encoding when a viewport exceeds its budget"] = function()
  local path = file .. ".ppm"
  local ppm = assert(io.open(path, "wb"))
  ppm:write("P6\n2 1\n255\n", ("\255\255\255"):rep(2))
  ppm:close()
  local encode = require("iara.features.pdf.sixel_ppm")
  local bands = vim.split(encode(path, 4096, 3600, 4096), "-", { plain = true })
  eq(#bands, 512)
  local tail = encode(path, 4096, 3600, 4096, #bands + 1, 600)
  eq(#vim.split(tail, "-", { plain = true }), 88)
end

T["partial color bands keep the palette and rightmost pixel"] = function()
  local path = file .. ".ppm"
  local ppm = assert(io.open(path, "wb"))
  local white, yellow = "\255\255\255", "\255\255\0"
  ppm:write("P6\n2 24\n255\n")
  ppm:write((white .. yellow):rep(12), (white .. white):rep(12))
  ppm:close()
  local render = require("iara.features.pdf.sixel_ppm")
  local full, palette, grayscale, lookup = render(path, 1, 24, 2, 1, 4, nil, 1)
  eq(grayscale, false)
  eq(full, "#0!1~$#2~-#0!1~$#2~-#0!1~-#0!1~")
  local partial, colors = render(path, 1, 24, 2, 2, 3, false, 1, lookup)
  eq(partial, "#0!1~$#2~-#0!1~")
  eq(colors, palette)
end

T["Sixel retains subtle shades of a colored page"] = function()
  local path = file .. ".ppm"
  local source = assert(io.open(path, "wb"))
  local first, second = string.char(12, 38, 61), string.char(16, 45, 74)
  source:write("P6\n2 6\n255\n", (first .. second):rep(6))
  source:close()
  local bands, palette = require("iara.features.pdf.sixel_ppm")(path, 2, 6, 2)
  eq(palette:find(";2;5;15;24", 1, true) ~= nil, true)
  eq(palette:find(";2;6;18;29", 1, true) ~= nil, true)
  eq(bands:find("$#2", 1, true) and bands:find("$#3", 1, true) ~= nil, true)
end

T["blank bands separate ink without carrying pixel masks"] = function()
  local path = file .. ".ppm"
  local ppm = assert(io.open(path, "wb"))
  local white = "\255\255\255"
  ppm:write("P6\n2 18\n255\n")
  for row = 0, 17 do
    local first = (row < 6 or row == 14) and "\0\0\0" or white
    ppm:write(first, white)
  end
  ppm:close()
  local render = require("iara.features.pdf.sixel_ppm")
  eq((render(path, 2, 18, 2)), "#63!2~$#0~-#63!2~-#63!2~$#0C")
end

T["Sixel slices retain colors and stay within viewport"] = function()
  local data = require("iara.features.pdf.sixel_data")
  local encoded = '\27P0;0;0q"1;1;8;24#0;2;0;0;0#1;2;100;100;100'
    .. "#1!8~-!8~#0$!8?-#1!8~-!8~\27\\"
  local raster = assert(data.decode(encoded))
  eq(raster.width, 8)
  local first, last = data.bounds(raster.height, 7, 13)
  local frame = assert(data.capture(raster, first, last))
  local slice, height = data.pack(frame, first, last)
  eq(height, 12)
  eq(
    slice,
    '\27P0;1;0q"1;1;8;12#0;2;0;0;0#1;2;100;100;100'
      .. "#1!8~#0$!8?-#0#1!8~\27\\"
  )
  eq(data.bounds(raster.height, 0, 5), nil)
  raster.bands[2] = nil
  eq((data.pack(frame, 2, 3)), slice)
end

return T
