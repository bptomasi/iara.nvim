-- Exercise the release downloader with local HTTP failure simulations.
local helpers = require("helpers")
local eq = MiniTest.expect.equality
local T = MiniTest.new_set()

local URL = "https://github.com/example/project/releases/download/v1/asset"
local ASSET = "verified asset\n"
local CURL = [[#!/bin/sh
while [ "$#" -gt 1 ]; do
  if [ "$1" = --output ]; then
    output=$2
    shift
  fi
  shift
done
printf '%s\n' "$1" >> "$DOWNLOAD_CALLS"
attempt=$(wc -l < "$DOWNLOAD_CALLS")
if [ "$attempt" -eq 1 ]; then
  printf 'curl: (22) HTTP 618\n' >&2
  exit 22
fi
if [ "$attempt" -eq 3 ] && [ "$RECOVER" = yes ]; then
  printf '%s' "$ASSET" > "$output"
else
  printf 'invalid download\n' > "$output"
fi
]]

local function executable(path, text)
  helpers.write_file(path, text)
  assert(vim.uv.fs_chmod(path, tonumber("755", 8)))
end

local function download(recover, directory_output)
  local dir = helpers.temp_dir()
  local output, calls = dir .. "/pinned tool", dir .. "/calls"
  if directory_output then
    vim.fn.mkdir(output)
  else
    helpers.write_file(output, "previous asset\n")
  end
  executable(dir .. "/curl", CURL)
  executable(dir .. "/sleep", "#!/bin/sh\nexit 0\n")
  local script = helpers.iara_dir .. "/scripts/download-release.sh"
  local argv = { "sh", script, URL, output, vim.fn.sha256(ASSET) }
  local result = helpers.run(argv, {
    env = {
      PATH = dir .. ":" .. vim.env.PATH,
      DOWNLOAD_CALLS = calls,
      RECOVER = recover,
      ASSET = ASSET,
    },
  })
  local contents = directory_output and vim.fn.readdir(output)
    or vim.fn.readfile(output)
  return result, contents, vim.fn.readfile(calls)
end

T["a failed request and bad checksum each get a fresh URL"] = function()
  local result, lines, calls = download("yes")
  eq(result.code, 0)
  eq(lines, { "verified asset" })
  eq(#calls, 3)
  eq(#vim.fn.uniq(vim.fn.sort(vim.deepcopy(calls))), 3)
  for _, url in ipairs(calls) do
    eq(vim.startswith(url, URL .. "?iara-download="), true)
  end
end

T["exhausting retries keeps the previous verified output"] = function()
  local result, lines, calls = download("no")
  eq(result.code, 1)
  eq(lines, { "previous asset" })
  eq(#calls, 3)
end

T["a directory at the output path fails and stays empty"] = function()
  local result, contents, calls = download("yes", true)
  eq(result.code, 1)
  eq(contents, {})
  eq(#calls, 3)
end

return T
