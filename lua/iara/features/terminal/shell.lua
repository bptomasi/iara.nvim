--- Convert Neovim's 'shell' option to argv using its shell-unquoting rules.
local M = {}

local function token(text, first)
  local bytes, quoted, index = {}, false, first
  while index <= #text do
    local byte = text:sub(index, index)
    if byte == '"' then
      quoted = not quoted
    elseif not quoted and (byte == " " or byte == "\t") then
      break
    else
      local after = text:sub(index + 1, index + 1)
      if quoted and byte == "\\" and (after == '"' or after == "\\") then
        byte, index = after, index + 1
      end
      bytes[#bytes + 1] = byte
    end
    index = index + 1
  end
  return table.concat(bytes), index
end

function M.argv(text)
  local result, index = {}, 1
  while true do
    local first = text:find("[^ \t]", index)
    if not first then
      return result
    end
    local value
    value, index = token(text, first)
    result[#result + 1] = value
  end
end

return M
