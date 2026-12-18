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

-- Locate the line break first. Trying a whitespace prefix at every
-- byte repeatedly scans the same spaces on long, single-line keys.
local function fold(text, start, newline)
  local stop = newline - 1
  if text:byte(stop) == 13 then
    stop = stop - 1
  end
  while stop >= start and (text:byte(stop) == 32 or text:byte(stop) == 9) do
    stop = stop - 1
  end
  local _, last = text:find("^[ \t\r\n]*", newline + 1)
  local _, count = text:sub(newline, last):gsub("\n", "")
  local space = count == 1 and " " or ("\n"):rep(count - 1)
  return text:sub(start, stop) .. space, last + 1
end

local special = {
  double_quote_scalar = "[\\\n]",
  single_quote_scalar = "['\n]",
}

function M.decode(text, kind)
  if kind ~= "plain_scalar" then
    text = text:sub(2, -2)
  end
  local pattern = special[kind] or "\n"
  local index = text:find(pattern)
  if not index then
    return text
  end
  local parts, start = {}, 1
  while index do
    local byte = text:sub(index, index)
    if byte == "\n" then
      parts[#parts + 1], start = fold(text, start, index)
    else
      parts[#parts + 1] = text:sub(start, index - 1)
      if byte == "'" then
        parts[#parts + 1], start = "'", index + 2
      else
        local value, next_index = escaped(text, index)
        if not value then
          return nil
        end
        parts[#parts + 1], start = value, next_index
      end
    end
    index = text:find(pattern, start)
  end
  parts[#parts + 1] = text:sub(start)
  return table.concat(parts)
end

return M
