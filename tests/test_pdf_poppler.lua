-- Integration coverage using the installed Poppler, with generated PDFs.
local helpers = require("helpers")
local eq = MiniTest.expect.equality

local function write_pdf(path, text)
  local stream = "BT /F1 24 Tf 72 700 Td (" .. text .. ") Tj ET"
  local objects = {
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792]"
      .. " /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ("<< /Length %d >>\nstream\n%s\nendstream"):format(#stream, stream),
  }
  local pdf = "%PDF-1.4\n"
  local offsets = { "0000000000 65535 f \n" }
  for i, object in ipairs(objects) do
    offsets[#offsets + 1] = ("%010d 00000 n \n"):format(#pdf)
    pdf = pdf .. ("%d 0 obj\n%s\nendobj\n"):format(i, object)
  end
  local trailer = "trailer\n<< /Root 1 0 R /Size 6 >>\nstartxref\n"
    .. ("%d\n%%%%EOF\n"):format(#pdf)
  pdf = pdf .. "xref\n0 6\n" .. table.concat(offsets) .. trailer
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

local function wait_text(text)
  eq(
    child.lua(
      [[
    local text = ...
    return vim.wait(5000, function()
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      return table.concat(lines, "\n"):find(text, 1, true) ~= nil
    end, 20)
  ]],
      { text }
    ),
    true
  )
end

T["reloads an open PDF after the document is replaced"] = function()
  local dir = helpers.temp_dir()
  local file, replacement = dir .. "/thesis.pdf", dir .. "/rebuilt.pdf"
  write_pdf(file, "First version")
  child.lua("vim.cmd.IaraPDF(...)", { file })
  wait_text("First version")
  local bufnr = child.api.nvim_get_current_buf()
  write_pdf(replacement, "Second version")
  assert(vim.uv.fs_rename(replacement, file))
  wait_text("Second version")
  eq(child.api.nvim_get_current_buf(), bufnr)
end

return T
