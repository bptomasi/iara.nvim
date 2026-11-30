--- Reading-order entries from Poppler's nested outline XML.
local M = {}

local entities = {
  amp = "&",
  lt = "<",
  gt = ">",
  quot = '"',
  apos = "'",
}

local function decode(entity)
  if entities[entity] then
    return entities[entity]
  end
  local hex = entity:match("^#x(%x+)$")
  local decimal = entity:match("^#(%d+)$")
  local value = hex and tonumber(hex, 16) or tonumber(decimal)
  if
    value
    and value > 0
    and value <= 0x10FFFF
    and not (value >= 0xD800 and value <= 0xDFFF)
  then
    return vim.fn.nr2char(value)
  end
end

local function label(text)
  text = text:gsub("&([%w#]+);", decode)
  text = vim.trim(text:gsub("%s+", " "))
  return text == "" and "Untitled section" or vim.fn.strtrans(text)
end

function M.parse(xml)
  local entries, parents = {}, {}
  local start = xml:find("<outline>", 1, true)
  if not start then
    return entries
  end
  local depth, last = 0, nil
  for tag, title in xml:sub(start):gmatch("<([^<>]+)>([^<]*)") do
    if tag == "outline" then
      depth = depth + 1
      parents[depth] = last
      if last then
        entries[last].branch = true
      end
    elseif tag == "/outline" then
      last, parents[depth] = parents[depth], nil
      depth = depth - 1
      if depth == 0 then
        break
      end
    elseif tag:match("^item%s") then
      local page = tonumber(tag:match('page="(%d+)"'))
      entries[#entries + 1] = {
        title = label(title),
        page = page and page > 0 and page or nil,
        depth = depth - 1,
        parent = parents[depth],
      }
      last = #entries
    end
  end
  return entries
end

function M.current(entries, page)
  local selected, nearest = 1, 0
  for index, entry in ipairs(entries) do
    if entry.page and entry.page <= page and entry.page >= nearest then
      selected, nearest = index, entry.page
    end
  end
  return selected
end

function M.visible(entries, expanded)
  local rows, skip = {}, math.huge
  for index, entry in ipairs(entries) do
    if entry.depth <= skip then
      rows[#rows + 1] = index
      skip = entry.branch and not expanded[index] and entry.depth or math.huge
    end
  end
  return rows
end

---Keep the ancestors of matching headings so their place stays visible.
function M.filter(entries, query)
  local pattern = vim.regex([[\c\V]] .. vim.fn.escape(query, "\\"))
  local shown, matches, rows, count = {}, {}, {}, 0
  for id, entry in ipairs(entries) do
    local first, last = pattern:match_str(entry.title)
    if first then
      matches[id] = { first, last }
      count = count + 1
      while id and not shown[id] do
        shown[id] = true
        id = entries[id].parent
      end
    end
  end
  for id in ipairs(entries) do
    if shown[id] then
      rows[#rows + 1] = id
    end
  end
  return rows, matches, count
end

return M
