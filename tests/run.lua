-- NeL test runner.
--
--   lua tests/run.lua            run with whatever Lua you start it with
--
-- tests/cases/*.nel    compiled for this Lua and run; stdout must match
--                      the .out file next to it (when there is one)
-- tests/errors/*.nel   must fail to compile; the first line is
--                      `// expect: some text` that must be in the error
-- Files starting with `_` are helpers (for borrow) and are not run alone.
-- A first line `// only: 5.4` runs a case only on that Lua version.

local root = (arg[0]:match("^(.*)[/\\]tests[/\\]") or ".")
package.path = root .. "/src/?.lua;" .. root .. "/src/?/init.lua;" .. package.path
local nel = require("nel")

local lua_bin = arg[-1] or "lua"
local version = _VERSION:match("%d+%.%d+")
local is_jit = rawget(_G, "jit") ~= nil

local function read(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

local function list(dir)
  local p = io.popen('ls "' .. dir .. '" 2>/dev/null')
  local files = {}
  for name in p:lines() do
    if name:match("%.nel$") and not name:match("^_") then files[#files + 1] = name end
  end
  p:close()
  table.sort(files)
  return files
end

local passed, failed, skipped = 0, 0, 0

local function fail(name, why)
  failed = failed + 1
  io.write("FAIL ", name, "\n", why, "\n\n")
end

for _, name in ipairs(list(root .. "/tests/cases")) do
  local path = root .. "/tests/cases/" .. name
  local src = read(path)
  local only = src:match("^// only: ([%d%.]+)")
  if only and (only ~= version or is_jit) then
    skipped = skipped + 1
  else
    local lua, err = nel.compile(src, path, { lua = nel.host_lua })
    if not lua then
      fail(name, tostring(err))
    else
      local tmp = os.tmpname()
      local f = io.open(tmp, "wb")
      f:write(lua)
      f:close()
      local p = io.popen('cd "' .. root .. '/tests/cases" && "' .. lua_bin .. '" "' .. tmp .. '" 2>&1')
      local out = p:read("*a")
      p:close()
      os.remove(tmp)
      local expected = read(path:gsub("%.nel$", ".out"))
      if expected and out ~= expected then
        fail(name, "--- expected\n" .. expected .. "--- got\n" .. out)
      elseif not expected and out:match("lua[%w%.]*: ") then
        fail(name, out)
      else
        passed = passed + 1
      end
    end
  end
end

for _, name in ipairs(list(root .. "/tests/errors")) do
  local path = root .. "/tests/errors/" .. name
  local src = read(path)
  local want = src:match("^// expect: ([^\n]+)")
  local lua, err = nel.compile(src, path, {})
  if lua then
    fail(name, "compiled, but it should have failed with: " .. tostring(want))
  elseif want and not tostring(err):find(want, 1, true) then
    fail(name, "expected an error containing: " .. want .. "\ngot:\n" .. tostring(err))
  else
    passed = passed + 1
  end
end

io.write(string.format("%s: %d passed, %d failed, %d skipped\n",
  is_jit and "LuaJIT" or _VERSION, passed, failed, skipped))
os.exit(failed == 0 and 0 or 1)
