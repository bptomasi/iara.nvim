-- Integration coverage using the installed Poppler, with generated PDFs.
local helpers = require("helpers")
local eq = MiniTest.expect.equality

local function pdf_objects(texts)
  local objects = {
    "<< /Type /Catalog /Pages 2 0 R >>",
    "",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
  }
  local kids = {}
  for _, text in ipairs(texts) do
    local page = #objects + 1
    kids[#kids + 1] = ("%d 0 R"):format(page)
    local description = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792]"
      .. " /Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>"
    objects[page] = description:format(page + 1)
    local stream = "BT /F1 24 Tf 72 700 Td (" .. text .. ") Tj ET"
    objects[page + 1] = ("<< /Length %d >>\nstream\n%s\nendstream"):format(
      #stream,
      stream
    )
  end
  objects[2] = ("<< /Type /Pages /Kids [%s] /Count %d >>"):format(
    table.concat(kids, " "),
    #kids
  )
  return objects
end

local function add_bookmarks(objects)
  local root = #objects + 1
  objects[1] = ("<< /Type /Catalog /Pages 2 0 R /Outlines %d 0 R >>"):format(
    root
  )
  objects[root] = ("<< /First %d 0 R /Last %d 0 R /Count 3 >>"):format(
    root + 1,
    root + 3
  )
  local chapter = "<< /Title (Introduction) /Parent %d 0 R"
    .. " /First %d 0 R /Last %d 0 R /Count 1 /Next %d 0 R"
    .. " /Dest [4 0 R /Fit] >>"
  objects[root + 1] = chapter:format(root, root + 2, root + 2, root + 3)
  objects[root + 2] = (
    "<< /Title (Methods & Notes) /Parent %d 0 R" .. " /Dest [6 0 R /Fit] >>"
  ):format(root + 1)
  objects[root + 3] = (
    "<< /Title (Conclusion) /Parent %d 0 R /Prev %d 0 R"
    .. " /Dest [8 0 R /Fit] >>"
  ):format(root, root + 1)
end

local function write_pdf(path, texts, bookmarks)
  local objects = pdf_objects(texts)
  if bookmarks then
    add_bookmarks(objects)
  end
  local pdf = "%PDF-1.4\n"
  local offsets = { "0000000000 65535 f \n" }
  for i, object in ipairs(objects) do
    offsets[#offsets + 1] = ("%010d 00000 n \n"):format(#pdf)
    pdf = pdf .. ("%d 0 obj\n%s\nendobj\n"):format(i, object)
  end
  local trailer =
    "trailer\n<< /Root 1 0 R /Size %d >>\nstartxref\n%d\n%%%%EOF\n"
  pdf = pdf
    .. ("xref\n0 %d\n"):format(#offsets)
    .. table.concat(offsets)
    .. trailer:format(#offsets, #pdf)
  helpers.write_file(path, pdf)
end

local child
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      if
        vim.fn.executable("pdfinfo") == 0
        or vim.fn.executable("pdftotext") == 0
      then
        MiniTest.skip("Poppler is required for the PDF integration test")
      end
      child = helpers.new_child()
      child.lua([[require("iara.features.pdf").setup()]])
    end,
    post_case = function()
      if child then
        child.stop()
        child = nil
      end
    end,
  },
})

local function wait_text(text, win)
  eq(
    child.lua(
      [[
    local text, win = ...
    return vim.wait(5000, function()
      local buf = win and vim.api.nvim_win_get_buf(win) or 0
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      return table.concat(lines, "\n"):find(text, 1, true) ~= nil
    end, 20)
  ]],
      { text, win }
    ),
    true
  )
end

T["reloads an open PDF after the document is replaced"] = function()
  local dir = helpers.temp_dir()
  local file, replacement = dir .. "/thesis.pdf", dir .. "/rebuilt.pdf"
  write_pdf(file, { "First version" })
  child.lua("vim.cmd.IaraPDF(...)", { file })
  wait_text("First version")
  local bufnr = child.api.nvim_get_current_buf()
  write_pdf(replacement, { "Second version" })
  assert(vim.uv.fs_rename(replacement, file))
  wait_text("Second version")
  eq(child.api.nvim_get_current_buf(), bufnr)
end

T["large PNG rendering keeps the requested pixel dimensions"] = function()
  if vim.fn.executable("pdftoppm") == 0 then
    MiniTest.skip("pdftoppm is required for PNG rendering")
  end
  local dir = helpers.temp_dir()
  local file = dir .. "/sharp.pdf"
  write_pdf(file, { "Small text at full resolution" })
  local rendered = child.lua(
    [[
    local file, prefix = ...
    local raster = require("iara.features.pdf.source")
    local done, result, failure
    raster.raster(file, 1, prefix, 2304, function(path, err, bytes)
      result, failure, done = { path, bytes }, err, true
    end, "png")
    assert(vim.wait(6000, function() return done end), "PNG render timed out")
    assert(result[1], failure)
    local width, height =
      require("iara.features.pdf.image_size").read(result[1])
    return { width, height, vim.fn.filereadable(prefix .. ".ppm"), result[2] }
  ]],
    { file, dir .. "/page" }
  )
  eq(rendered[1], 1781)
  eq(rendered[2], 2304)
  eq(rendered[3], 0)
  eq(rendered[4] > 0, true)
end

local function search_marks()
  return child.lua([[
    local rows = {}
    local ns = vim.api.nvim_get_namespaces()["iara.pdf.search"]
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {
      details = true,
    })) do
      rows[#rows + 1] = { mark[3], mark[4].hl_group }
    end
    return rows
  ]])
end

local function wait_marks(expected)
  eq(
    vim.wait(3000, function()
      return vim.deep_equal(search_marks(), expected)
    end, 20),
    true
  )
end

T["searches real PDF text in both directions and wraps"] = function()
  local file = helpers.temp_dir() .. "/search.pdf"
  write_pdf(file, { "Needle and Needle", "Different text", "Needle last" })
  child.lua("vim.cmd.IaraPDF(...)", { file })
  wait_text("Needle and Needle")
  child.lua([[
    vim.ui.input = function(opts, cb)
      vim.g.search_prompt = opts.prompt
      cb("Needle")
    end
  ]])
  child.type_keys("/")
  eq(child.g.search_prompt, "/")
  wait_marks({ { 0, "CurSearch" }, { 11, "Search" } })
  child.type_keys("n")
  wait_marks({ { 0, "Search" }, { 11, "CurSearch" } })
  child.type_keys("n")
  wait_text("Needle last")
  wait_marks({ { 0, "CurSearch" } })
  child.type_keys("n")
  wait_text("Needle and Needle")
  wait_marks({ { 0, "CurSearch" }, { 11, "Search" } })
  child.type_keys("?")
  eq(child.g.search_prompt, "?")
  wait_text("Needle last")
  child.type_keys("n")
  wait_marks({ { 0, "Search" }, { 11, "CurSearch" } })
  child.type_keys("N")
  wait_text("Needle last")
  child.type_keys("<Esc>")
  wait_marks({})
  child.type_keys("n")
  wait_marks({ { 0, "Search" }, { 11, "CurSearch" } })
end

local function open_outline_pdf()
  if vim.fn.executable("pdftohtml") == 0 then
    MiniTest.skip("pdftohtml is required for the PDF outline integration")
  end
  local file = helpers.temp_dir() .. "/contents.pdf"
  write_pdf(file, { "Introduction", "Methods page", "Conclusion" }, true)
  child.lua("vim.cmd.IaraPDF(...)", { file })
  wait_text("Introduction")
  return child.api.nvim_get_current_win()
end

T["saved Ask AI source jumps before PDF metadata is ready"] = function()
  local file = helpers.temp_dir() .. "/source 100%.pdf"
  write_pdf(file, { "First page", "Saved excerpt", "Last page" })
  child.lua(
    [[
    local origin = require("iara.extras.ai.origin")
    local source = require("iara.features.pdf.source")
    local text = source.text
    _G.pages_read = {}
    source.text = function(path, page, done)
      table.insert(_G.pages_read, page)
      return text(path, page, done)
    end
    assert(origin.open({ kind = "pdf", path = ..., page = 2 }))
  ]],
    { file }
  )
  wait_text("Saved excerpt")
  eq(child.api.nvim_buf_get_name(0), file)
  eq(child.lua_get("_G.pages_read"), { 2 })
end

T["keeps a saved page jump when the opening PDF is replaced"] = function()
  local dir = helpers.temp_dir()
  local file, replacement = dir .. "/old.pdf", dir .. "/replacement.pdf"
  write_pdf(file, { "Old first page", "Old second page" })
  write_pdf(replacement, { "New first page", "New second page" })
  child.lua(
    [[
    local path, replacement = ...
    local origin = require("iara.extras.ai.origin")
    assert(origin.open({ kind = "pdf", path = path, page = 2 }))
    assert(vim.uv.fs_rename(replacement, path))
  ]],
    { file, replacement }
  )
  wait_text("New second page")
end

local function outline_windows()
  return unpack(child.lua([[
    local api = vim.api
    assert(vim.wait(3000, function()
      local config = api.nvim_win_get_config(0)
      return config.title ~= nil
    end, 20))
    local input = api.nvim_get_current_win()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      local config = api.nvim_win_get_config(win)
      if win ~= input and config.relative == "editor" then
        return { input, win }
      end
    end
  ]]))
end

T["opens the outline picker and jumps to an expanded subsection"] = function()
  local reading = open_outline_pdf()
  child.type_keys("gO")
  local prompt, menu = outline_windows()
  wait_text(" \u{f460}  Introduction\n ◦  Conclusion", menu)
  eq(child.api.nvim_get_mode().mode, "n")
  local top = child.api.nvim_win_get_config(prompt)
  local config = child.api.nvim_win_get_config(menu)
  eq(top.border[5][1], "┤")
  eq(config.row, top.row + 3)
  eq(config.col, top.col)
  eq(config.width, top.width)
  child.type_keys("l")
  wait_text(" \u{f47c}  Introduction\n   ◦  Methods & Notes", menu)
  child.type_keys("j", "<CR>")
  wait_text("Methods page")
  eq(child.api.nvim_get_current_win(), reading)
  eq(child.api.nvim_win_is_valid(menu), false)
  eq(child.api.nvim_win_is_valid(prompt), false)
  child.cmd("IaraPDFContents")
  local _, reopened = outline_windows()
  wait_text("Methods & Notes", reopened)
  eq(child.api.nvim_win_get_cursor(reopened)[1], 2)
  child.type_keys("q")
  eq(child.api.nvim_get_current_win(), reading)
end

T["filters collapsed PDF sections from the picker prompt"] = function()
  local reading = open_outline_pdf()
  child.type_keys("gO")
  local prompt, menu = outline_windows()
  child.type_keys("i", "missing")
  wait_text("No matching sections", menu)
  child.type_keys("<C-u>", "methods", "<Esc>")
  wait_text(" \u{f47c}  Introduction\n   ◦  Methods & Notes", menu)
  eq(child.api.nvim_get_current_win(), prompt)
  eq(child.api.nvim_get_mode().mode, "n")
  local buf = child.api.nvim_win_get_buf(menu)
  local rows = child.api.nvim_buf_get_lines(buf, 0, -1, false)
  eq(#rows, 2)
  eq(rows[1]:find("Introduction", 1, true) ~= nil, true)
  eq(child.api.nvim_win_get_cursor(menu)[1], 2)
  child.type_keys("<CR>")
  wait_text("Methods page")
  eq(child.api.nvim_get_current_win(), reading)
end

return T
