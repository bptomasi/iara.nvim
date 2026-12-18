--- Keep recent Kitty uploads separate from their on-screen placements.
local protocol = require("iara.features.pdf.kitty_protocol")
local M = {}
local paths, ids, idle = {}, {}, {}
local idle_bytes = 0
local next_id = 0xB1000000
local max_idle = 8
local max_bytes = 64 * 1024 * 1024

local function leave_idle(image)
  for index, cached in ipairs(idle) do
    if cached == image then
      table.remove(idle, index)
      idle_bytes = idle_bytes - image.bytes
      return true
    end
  end
end

local function delete_image(image, out)
  leave_idle(image)
  if paths[image.path] == image then
    paths[image.path] = nil
  end
  ids[image.id] = nil
  if image.uploaded then
    out[#out + 1] = protocol.packet(("a=d,d=I,q=2,i=%d"):format(image.id))
    image.uploaded = false
  end
end

function M.hold(path)
  local image = paths[path]
  if image then
    if leave_idle(image) then
      -- Terminals may evict a placement-free upload under storage pressure.
      image.can_retry = true
    end
  else
    local width, height, offset =
      require("iara.features.pdf.image_size").read(path)
    next_id = next_id + 1
    image = {
      id = next_id,
      path = path,
      offset = offset,
      width = width,
      height = height,
      bytes = width * height * 4,
      references = 0,
      revision = 0,
    }
    paths[path], ids[image.id] = image, image
  end
  image.references = image.references + 1
  return image
end

function M.release(image, out)
  image.references = image.references - 1
  if image.references > 0 then
    return
  end
  if image.retired or not image.uploaded or image.bytes > max_bytes then
    return delete_image(image, out)
  end
  idle[#idle + 1] = image
  idle_bytes = idle_bytes + image.bytes
  while #idle > max_idle or idle_bytes > max_bytes do
    delete_image(idle[1], out)
  end
end

function M.forget(path, out)
  local image = paths[path]
  if image then
    paths[path] = nil
    image.retired = true
    if image.references == 0 then
      delete_image(image, out)
    end
  end
end

function M.clear(out)
  for _, image in pairs(ids) do
    delete_image(image, out)
  end
end

local function transmit(image, out)
  -- Poppler P6 stores packed RGB immediately after its header.
  if image.offset then
    local control = "a=t,f=24,q=2,i=%d,t=f,s=%d,v=%d,O=%d,S=%d"
    local width, height = image.width, image.height
    out[#out + 1] = protocol.packet(
      control:format(image.id, width, height, image.offset, width * height * 3),
      vim.base64.encode(image.path)
    )
    return true
  end
  local control = ("a=t,f=100,q=2,i=%d,"):format(image.id)
  if not vim.env.SSH_CONNECTION and not vim.env.SSH_TTY then
    out[#out + 1] =
      protocol.packet(control .. "t=f", vim.base64.encode(image.path))
    return true
  end
  local file, err = io.open(image.path, "rb")
  if not file then
    return nil, err
  end
  local png, read_err = file:read("*a")
  file:close()
  if not png then
    return nil, read_err
  end
  protocol.chunks(control, vim.base64.encode(png), out)
  return true
end

function M.upload(image, out)
  if image.uploaded then
    return true
  end
  local ok, err = transmit(image, out)
  if ok then
    image.uploaded = true
    image.revision = image.revision + 1
  end
  return ok, err
end

function M.missing(sequence)
  if type(sequence) ~= "string" then
    return false
  end
  local control = sequence:match("^\27_G([^;]+);ENOENT:")
  local id = control and tonumber(control:match("i=(%d+)"))
  local image = ids[id]
  if
    image
    and image.can_retry
    and image.references > 0
    and not image.retired
  then
    image.uploaded, image.can_retry = false, false
    return true
  end
  return false
end

return M
