--- Decode YAML flow scalars from the spelling returned by Tree-sitter.
local M = {}
local escapes = {
  ["0"] = "\0",
  a = "\a",
  b = "\b",
  t = "\t",
  ["\t"] = "\t",
  n = "\n",
  v = "\v",
  f = "\f",
  r = "\r",
  e = "\27",
  [" "] = " ",
  ['"'] = '"',
  ["/"] = "/",
  ["\\"] = "\\",
  N = "\194\133",
  _ = "\194\160",
  L = "\226\128\168",
  P = "\226\128\169",
}
local lengths = { x = 2, u = 4, U = 8 }

local function escaped(text, index)
  local start, finish = text:find("^\r?\n[ \t]*", index + 1)
  if start then
    return "", finish + 1
  end
  local key = text:sub(index + 1, index + 1)
  if escapes[key] then
    return escapes[key], index + 2
  end
  local length = lengths[key]
  local hex = length and text:sub(index + 2, index + 1 + length)
  if not hex or #hex ~= length or hex:find("[^%x]") then
    return nil
  end
  local code = tonumber(hex, 16)
  if code > 0x10FFFF or (code >= 0xD800 and code <= 0xDFFF) then
    return nil
  end
  return code == 0 and "\0" or vim.fn.nr2char(code), index + 2 + length
end

local function flow_break(text, index)
  local first, last = text:find("^[ \t]*\r?\n[ \t\r\n]*", index)
  if first then
    local _, count = text:sub(first, last):gsub("\n", "")
    return count == 1 and " " or ("\n"):rep(count - 1), last + 1
  end
end

local function decode(text, kind)
  local parts, index = {}, 1
  while index <= #text do
    local byte = text:sub(index, index)
    local chunk, next_index
    if byte == "\\" and kind == "double_quote_scalar" then
      chunk, next_index = escaped(text, index)
      if not chunk then
        return nil
      end
    elseif byte == "'" and kind == "single_quote_scalar" then
      chunk, next_index = "'", index + 2
    else
      chunk, next_index = flow_break(text, index)
      chunk, next_index = chunk or byte, next_index or index + 1
    end
    parts[#parts + 1], index = chunk, next_index
  end
  return table.concat(parts)
end

function M.decode(text, kind)
  if kind ~= "plain_scalar" then
    text = text:sub(2, -2)
  end
  return decode(text, kind)
end

return M
