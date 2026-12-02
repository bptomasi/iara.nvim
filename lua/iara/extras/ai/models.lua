--- Model and effort choices for a single Ask AI conversation.
local proc = require("iara.core.proc")

local M = {}
local default_model = { label = "CLI default" }
local custom_model = { label = "Enter a model ID…", custom = true }
local generic_efforts = { "low", "medium", "high", "xhigh", "max" }
local claude_models = {
  { id = "sonnet", label = "Sonnet" },
  { id = "opus", label = "Opus" },
  { id = "haiku", label = "Haiku" },
}

local function valid_id(id)
  return type(id) == "string"
    and #id <= 256
    and id:match("^[%w][%w_./:%[%]+%-]*$") ~= nil
end

local function codex_efforts(model)
  local efforts = {}
  local levels = model.supported_reasoning_levels
  for _, level in ipairs(type(levels) == "table" and levels or {}) do
    if type(level) == "table" and valid_id(level.effort) then
      efforts[#efforts + 1] = level.effort
    end
  end
  return efforts
end

local function catalog(output)
  local ok, data = pcall(vim.json.decode, output or "")
  if not ok or type(data) ~= "table" or type(data.models) ~= "table" then
    return {}
  end
  local models = {}
  for _, model in ipairs(data.models) do
    if
      type(model) == "table"
      and model.visibility == "list"
      and valid_id(model.slug)
    then
      local label = type(model.display_name) == "string" and model.display_name
        or model.slug
      models[#models + 1] = {
        id = model.slug,
        label = vim.fn.strtrans(label),
        efforts = codex_efforts(model),
      }
    end
  end
  return models
end

local function load_models(conversation, done)
  if conversation.backend == "claude" then
    done(claude_models)
    return
  end
  local argv = vim.list_extend(vim.deepcopy(conversation.command), {
    "debug",
    "models",
  })
  return proc.spawn(argv, {
    cwd = conversation.cwd,
    tag = "iara-ai-models",
    timeout_ms = 4000,
    stdout = { mode = "collect", max_bytes = 4 * 1024 * 1024 },
    on_complete = function(result)
      local models = result.status == "exited"
          and result.code == 0
          and catalog(result.stdout)
        or {}
      done(models, #models == 0)
    end,
  })
end

local function selected_row(items, selected)
  for index, item in ipairs(items) do
    if selected(item) then
      return index
    end
  end
end

local function pick_effort(model, current, below, active, done)
  local choices = { { label = "CLI default" } }
  for _, level in ipairs(model.efforts or generic_efforts) do
    choices[#choices + 1] = { label = level, effort = level }
  end
  local function selected(item)
    return model.id == current.model and item.effort == current.effort
  end
  vim.ui.select(choices, {
    prompt = "Reasoning effort · " .. model.label,
    below = below,
    initial = selected_row(choices, selected),
    kind = "iara_ask_effort",
    format_item = function(item)
      return (selected(item) and "✓ " or "  ") .. item.label
    end,
  }, function(item)
    if active() then
      done(
        item and { model = model.id, label = model.label, effort = item.effort }
      )
    end
  end)
end

local function pick_custom(conversation, below, active, done)
  vim.ui.input(
    { prompt = "Model ID", default = conversation.model },
    function(id)
      if not active() then
        return
      end
      id = id and vim.trim(id)
      if id and not valid_id(id) then
        vim.notify("Iara: invalid model ID", vim.log.levels.WARN)
      end
      if not valid_id(id) then
        return done()
      end
      pick_effort({ id = id, label = id }, conversation, below, active, done)
    end
  )
end

--- Pick the model and effort together so cancellation keeps both settings.
function M.pick(conversation, below, active, done)
  return load_models(conversation, function(models, unavailable)
    if not active() then
      return
    end
    if unavailable then
      vim.notify(
        "Iara: Codex model catalog unavailable. Enter a model ID.",
        vim.log.levels.INFO
      )
    end
    local items = vim.list_extend({ default_model }, models)
    items[#items + 1] = custom_model
    local function selected(item)
      return not item.custom and item.id == conversation.model
    end
    vim.ui.select(items, {
      prompt = "Ask AI model",
      below = below,
      initial = selected_row(items, selected),
      kind = "iara_ask_model",
      format_item = function(item)
        return (selected(item) and "✓ " or "  ") .. item.label
      end,
    }, function(item)
      if not active() then
        return
      end
      if not item then
        return done()
      elseif item.custom then
        return pick_custom(conversation, below, active, done)
      end
      pick_effort(item, conversation, below, active, done)
    end)
  end)
end

return M
