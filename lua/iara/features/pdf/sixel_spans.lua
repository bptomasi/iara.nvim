--- Keep a horizontal interval and pixel mask from one Sixel band.
local band_mask = require("bit").band
local M = {}

function M.run(count, mask)
  if count == 0 then
    return ""
  end
  local char = string.char(63 + mask)
  return count > 3 and ("!%d%s"):format(count, char) or char:rep(count)
end

local function put_span(out, state, count, bits, box, mask)
  local left = math.max(state.x, box.left)
  local right = math.min(state.x + count, box.right)
  local affected = band_mask(bits, mask)
  if left < right and affected ~= 0 then
    if state.color ~= state.sent then
      out[#out + 1] = state.color
      state.sent = state.color
    end
    out[#out + 1] = M.run(left - state.drawn, 0)
    out[#out + 1] = M.run(right - left, affected)
    state.drawn = right
  end
  state.x = state.x + count
end

function M.clip(out, band, box, mask, origin)
  origin = origin or 0
  local state = { x = 0, drawn = origin, color = "#0" }
  local index = 1
  while index <= #band do
    local byte = band:byte(index)
    if byte == 36 then
      if state.drawn > origin then
        out[#out + 1] = "$"
      end
      state.x, state.drawn = 0, origin
    elseif byte == 35 then
      local stop = band:find("%D", index + 1) or #band + 1
      state.color = band:sub(index, stop - 1)
      index = stop - 1
    elseif byte == 33 then
      local stop = band:find("%D", index + 1)
      local count = stop and tonumber(band:sub(index + 1, stop - 1))
      if not count then
        return
      end
      put_span(out, state, count, band:byte(stop) - 63, box, mask)
      index = stop
    elseif byte >= 63 then
      put_span(out, state, 1, byte - 63, box, mask)
    end
    index = index + 1
  end
end

return M
