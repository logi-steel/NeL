-- NeL: Not enough Lua. Library entry point.

local diag = require("nel.diag")
local lexer = require("nel.lexer")
local parser = require("nel.parser")
local codegen = require("nel.codegen")
local expand = require("nel.expand")
local checker = require("nel.checker")

local M = {}

M.version = "0.1.0"

-- Compile NeL source to Lua source.
--   opts.lua = "5.1"        Lua 5.1 compatible output (no goto)
--   opts.read_file(path)    how to load files for `borrow file.name`
-- Returns: lua_code, nil, warnings
--      or: nil, errors, warnings
-- errors and every warning can be printed with tostring().
function M.compile(src, file, opts)
  file = file or "?"
  opts = opts or {}
  diag.sources[file] = src
  local warnings = {}
  local ok, res = pcall(function()
    local tokens = lexer.lex(src, file)
    local tree = parser.parse(tokens, file)
    expand.expand(tree, file, opts)
    local errors, warns = checker.check(tree, file)
    warnings = warns
    if #errors > 0 then return { failed = errors } end
    return codegen.generate(tree, opts)
  end)
  if not ok then
    if diag.is(res) then return nil, diag.list({ res }), warnings end
    error(res, 0)
  end
  if type(res) == "table" then return nil, diag.list(res.failed), warnings end
  return res, nil, warnings
end

local loadstr = loadstring or load

-- Lua 5.1 without LuaJIT has no goto, so it needs the 5.1 style output
M.host_lua = (_VERSION == "Lua 5.1" and not rawget(_G, "jit")) and "5.1" or "5.4"

-- Compile and load a chunk for the Lua that is running right now.
-- Errors at runtime point at the .nel lines.
function M.load(src, file, opts)
  opts = opts or {}
  if not opts.lua then opts.lua = M.host_lua end
  local lua, err = M.compile(src, file, opts)
  if not lua then return nil, err end
  return loadstr(lua, "@" .. file)
end

function M.loadfile(path, opts)
  local f, ioerr = io.open(path, "rb")
  if not f then return nil, ioerr end
  local src = f:read("*a")
  f:close()
  return M.load(src, path, opts)
end

return M
