--- Kitty graphics packets shared by the page and the text overlay.
local M = {}
local escape = "\27"

function M.packet(control, payload)
  local packet = escape
    .. "_G"
    .. control
    .. ";"
    .. (payload or "")
    .. escape
    .. "\\"
  if vim.env.TMUX then
    return escape
      .. "Ptmux;"
      .. packet:gsub(escape, escape .. escape)
      .. escape
      .. "\\"
  end
  return packet
end

function M.chunks(control, payload, out)
  for first = 1, #payload, 4096 do
    local last = math.min(#payload, first + 4095)
    local more = last < #payload and 1 or 0
    out[#out + 1] = M.packet(control .. "m=" .. more, payload:sub(first, last))
    control = ""
  end
end

function M.send(out)
  if #out > 0 then
    vim.api.nvim_ui_send(
      "\27[?2026h\0277" .. table.concat(out) .. "\0278\27[?2026l"
    )
  end
end

function M.move(row, col)
  return ("\27[%d;%dH"):format(row, col)
end

return M
