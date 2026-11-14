-- Command line: nel build / run / check / version

local nel = require("nel")

local M = {}

local USAGE = [[
NeL ]] .. nel.version .. [[ (Not enough Lua)

usage:
  nel build <file.nel>... [-o out.lua] [--lua 5.1]   compile to Lua
  nel run <file.nel> [args...]                     compile and run
  nel check <file.nel>...                          only report errors
  nel version

--lua 5.1   generate code for Lua 5.1 (no goto); default output runs on
            Lua 5.2, 5.3, 5.4 and LuaJIT]]

local function read_file(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local s = f:read("*a")
  f:close()
  return s
end

local function write_file(path, s)
  local f, err = io.open(path, "wb")
  if not f then return nil, err end
  f:write(s)
  f:close()
  return true
end

local function fail(msg)
  io.stderr:write(msg, "\n")
  os.exit(2)
end

local function parse_flags(args)
  local opts, files, out = {}, {}, nil
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--lua" then
      opts.lua = args[i + 1]
      if opts.lua ~= "5.1" and opts.lua ~= "5.2" and opts.lua ~= "5.3" and opts.lua ~= "5.4" and opts.lua ~= "jit" then
        fail("nel: --lua expects 5.1, 5.2, 5.3, 5.4 or jit")
      end
      i = i + 2
    elseif a == "-o" then
      out = args[i + 1]
      if not out then fail("nel: -o needs a file name") end
      i = i + 2
    elseif a:sub(1, 1) == "-" then
      fail("nel: unknown option " .. a)
    else
      files[#files + 1] = a
      i = i + 1
    end
  end
  return opts, files, out
end

local function compile_file(path, opts)
  local src, err = read_file(path)
  if not src then fail("nel: can't read " .. path .. ": " .. tostring(err)) end
  local lua, d, warnings = nel.compile(src, path, opts)
  for _, w in ipairs(warnings or {}) do
    io.stderr:write(tostring(w), "\n\n")
  end
  if not lua then
    io.stderr:write(tostring(d), "\n")
    return nil
  end
  return lua
end

function M.main(args)
  local cmd = args[1]
  local rest = {}
  for i = 2, #args do rest[#rest + 1] = args[i] end

  if cmd == nil or cmd == "help" or cmd == "-h" or cmd == "--help" then
    print(USAGE)
    return 0
  end

  if cmd == "version" or cmd == "--version" then
    print("NeL " .. nel.version)
    return 0
  end

  if cmd == "build" or cmd == "check" then
    local opts, files, out = parse_flags(rest)
    if #files == 0 then fail("nel: no input files") end
    if out and #files > 1 then fail("nel: -o works with a single input file") end
    local failed = 0
    for _, path in ipairs(files) do
      local lua = compile_file(path, opts)
      if not lua then
        failed = failed + 1
      elseif cmd == "build" then
        local target = out or (path:gsub("%.nel$", "") .. ".lua")
        local ok, err = write_file(target, lua)
        if not ok then fail("nel: can't write " .. target .. ": " .. tostring(err)) end
      end
    end
    return failed > 0 and 1 or 0
  end

  if cmd == "run" then
    local path = rest[1]
    if not path then fail("nel: run needs a file") end
    local script_args = {}
    for i = 2, #rest do script_args[#script_args + 1] = rest[i] end
    local lua = compile_file(path, { lua = nel.host_lua })
    if not lua then return 1 end
    local loadstr = loadstring or load
    local chunk, err = loadstr(lua, "@" .. path)
    if not chunk then fail("nel: internal error, generated Lua does not load: " .. tostring(err)) end
    local new_arg = { [0] = path }
    for i, a in ipairs(script_args) do new_arg[i] = a end
    arg = new_arg
    local unpack = unpack or table.unpack
    -- the launcher tail-calls this, so the program runs without the
    -- compiler's frames on the stack and errors are reported by Lua itself
    return function() return chunk(unpack(script_args)) end
  end

  fail("nel: unknown command `" .. tostring(cmd) .. "`\n\n" .. USAGE)
end

return M
