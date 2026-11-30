--- Resolve documentation links without blocking input.
local M = {}

local api = vim.api
local LINK = "textDocument/documentLink"
local RESOLVE = "documentLink/resolve"
local TIMEOUT_MS = 4000
local active

local function literal_target(buf, cursor)
  local point = { cursor[1] - 1, cursor[2] }
  local marks = api.nvim_buf_get_extmarks(buf, -1, point, point, {
    details = true,
    type = "highlight",
    overlap = true,
  })
  for _, mark in ipairs(marks) do
    if mark[4].url then
      return mark[4].url
    end
  end
  local file = vim.fn.expand("<cfile>")
  if file:match("^%a[%w+.-]*://") then
    return file
  end
end

local function links_at_cursor(buf, pos, encoding, links)
  local deferred
  for _, link in ipairs(links) do
    local range = link.range
    if
      range.start.line <= pos[1]
      and pos[1] <= range["end"].line
      and vim.range.lsp(buf, range, encoding):has(pos)
    then
      if type(link.target) == "string" and link.target ~= "" then
        return link
      end
      deferred = deferred or link
    end
  end
  return nil, deferred
end

local function find_link(buf, cursor, responses)
  local pos = vim.pos.cursor(buf, cursor)
  local deferred, resolver
  for id, response in vim.spairs(responses) do
    local client = vim.lsp.get_client_by_id(id)
    if client and not response.error and type(response.result) == "table" then
      local link, candidate =
        links_at_cursor(buf, pos, client.offset_encoding, response.result)
      if link then
        return link
      end
      if
        not deferred
        and candidate
        and client:supports_method(RESOLVE, buf)
      then
        deferred, resolver = candidate, client
      end
    end
  end
  return deferred, resolver
end

local function open_target(target)
  if vim.startswith(target, "file://") then
    target = vim.uri_to_fname(target)
  end
  local _, err = vim.ui.open(target)
  if err then
    vim.notify(err, vim.log.levels.WARN)
  end
end

local function at_origin(origin)
  return api.nvim_get_current_win() == origin.win
    and api.nvim_get_current_buf() == origin.buf
    and api.nvim_buf_get_changedtick(origin.buf) == origin.tick
    and vim.deep_equal(api.nvim_win_get_cursor(origin.win), origin.cursor)
    and api.nvim_get_mode().mode == "n"
end

local function local_target(buf)
  local file = vim.fn.expand("<cfile>")
  if file == "" then
    return
  end
  local name = api.nvim_buf_get_name(buf)
  local dir = name ~= "" and vim.fs.dirname(name)
  if dir and not vim.startswith(file, "/") then
    local relative = vim.fs.joinpath(dir, file)
    if vim.uv.fs_stat(relative) then
      return relative
    end
  end
  return vim.uv.fs_stat(file) and file or nil
end

local function fallback(buf, hover)
  local file = local_target(buf)
  if file then
    open_target(file)
  elseif
    #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/hover" }) > 0
  then
    hover()
  else
    vim.notify("No documentation available here", vim.log.levels.INFO)
  end
end

local function clear_timeout(origin)
  if origin.timer and not origin.timer:is_closing() then
    origin.timer:close()
  end
end

local function cancel(origin)
  clear_timeout(origin)
  if origin.cancel_links then
    origin.cancel_links()
  end
  local client, id = origin.resolver, origin.resolve_id
  if id and client.requests[id] then
    client:cancel_request(id)
  end
end

local function request_links(origin, finish)
  local buf, cursor = origin.buf, origin.cursor
  local params = { textDocument = vim.lsp.util.make_text_document_params(buf) }
  return vim.lsp.buf_request_all(buf, LINK, params, function(responses)
    if active ~= origin then
      return
    end
    if not at_origin(origin) then
      finish()
      return
    end
    local link, resolver = find_link(buf, cursor, responses)
    if not resolver then
      finish(link and link.target)
      return
    end
    local sent, id = resolver:request(RESOLVE, link, function(err, resolved)
      finish(not err and type(resolved) == "table" and resolved.target or nil)
    end, buf)
    if sent then
      origin.resolver, origin.resolve_id = resolver, id
    else
      finish()
    end
  end)
end

local function current_origin()
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  return {
    win = win,
    buf = buf,
    cursor = api.nvim_win_get_cursor(win),
    tick = api.nvim_buf_get_changedtick(buf),
  }
end

local function complete(origin, target, hover)
  if active ~= origin then
    return
  end
  active = nil
  clear_timeout(origin)
  if not at_origin(origin) then
    return
  end
  if type(target) == "string" and target ~= "" then
    open_target(target)
  else
    fallback(origin.buf, hover)
  end
end

function M.open(hover)
  local origin, previous = current_origin(), active
  active = origin
  if previous then
    cancel(previous)
  end
  local function finish(target)
    complete(origin, target, hover)
  end
  local buf = origin.buf
  local target = literal_target(buf, origin.cursor)
  if target or #vim.lsp.get_clients({ bufnr = buf, method = LINK }) == 0 then
    finish(target)
    return
  end
  origin.cancel_links = request_links(origin, finish)
  if active == origin then
    origin.timer = vim.defer_fn(function()
      if active == origin then
        finish()
        cancel(origin)
      end
    end, TIMEOUT_MS)
  end
end

return M
